package com.glitch_vpn.core

import android.app.ForegroundServiceStartNotAllowedException
import kotlin.test.Test
import kotlin.test.assertFalse
import kotlin.test.assertTrue

internal class ForegroundStartTest {
    @Test
    fun aServiceThatIsAlreadyForegroundStillUsesAPlainStart() {
        assertFalse(requiresForegroundStart(25, inForeground = false))
        assertTrue(requiresForegroundStart(26, inForeground = false))
        assertTrue(requiresForegroundStart(36, inForeground = false))
        assertFalse(requiresForegroundStart(36, inForeground = true))
    }

    @Test
    fun onlyTheSpecificAndroidRefusalGetsTheForegroundStartCode() {
        val rejected = ForegroundServiceStartNotAllowedException("start refused")
        assertTrue(rejected.foregroundStartNotAllowed(31))
        assertFalse(rejected.foregroundStartNotAllowed(30))
        assertFalse(IllegalStateException().foregroundStartNotAllowed(31))
        assertFalse(SecurityException().foregroundStartNotAllowed(31))
    }
}
