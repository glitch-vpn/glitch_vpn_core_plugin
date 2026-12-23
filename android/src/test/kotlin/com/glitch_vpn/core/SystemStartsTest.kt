package com.glitch_vpn.core

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

internal class SystemStartsTest {
    @Test
    fun bootAndPackageReplaceHaveTheirOwnReasons() {
        assertEquals("boot", SystemStarts.REASON_BOOT)
        assertEquals("update", SystemStarts.REASON_UPDATE)
        assertEquals(
            SystemStarts.REASON_BOOT,
            SystemStarts.systemStartReason(SystemStarts.ACTION_BOOT, intentPresent = true),
        )
        assertEquals(
            SystemStarts.REASON_UPDATE,
            SystemStarts.systemStartReason(
                SystemStarts.ACTION_PACKAGE_REPLACED,
                intentPresent = true,
            ),
        )
        assertTrue(SystemStarts.owesForeground(SystemStarts.REASON_BOOT))
        assertTrue(SystemStarts.owesForeground(SystemStarts.REASON_UPDATE))
    }

    @Test
    fun aQuickActionHasItsOwnReasonAndARestartAfterItIsARestart() {
        assertEquals("quickAction", SystemStarts.REASON_QUICK_ACTION)
        val quick = GlitchVpnService.ACTION_QUICK_START
        assertEquals(SystemStarts.REASON_QUICK_ACTION, SystemStarts.systemStartReason(quick, intentPresent = true))
        assertEquals(SystemStarts.REASON_RESTART, SystemStarts.systemStartReason(null, intentPresent = false))
        assertTrue(SystemStarts.owesForeground(SystemStarts.REASON_QUICK_ACTION))
    }

    @Test
    fun aMissingIntentIsARestartAndEveryOtherStartStaysAlwaysOn() {
        assertEquals("restart", SystemStarts.REASON_RESTART)
        assertEquals("alwaysOn", SystemStarts.REASON_ALWAYS_ON)
        assertEquals(
            SystemStarts.REASON_RESTART,
            SystemStarts.systemStartReason(null, intentPresent = false),
        )
        // A present intent with no action is still the system's own start.
        assertEquals(
            SystemStarts.REASON_ALWAYS_ON,
            SystemStarts.systemStartReason(null, intentPresent = true),
        )
        assertEquals(
            SystemStarts.REASON_ALWAYS_ON,
            SystemStarts.systemStartReason("android.net.VpnService", intentPresent = true),
        )
        assertEquals(
            SystemStarts.REASON_ALWAYS_ON,
            SystemStarts.systemStartReason("com.example.UNKNOWN", intentPresent = true),
        )
        assertFalse(SystemStarts.owesForeground(SystemStarts.REASON_RESTART))
        assertFalse(SystemStarts.owesForeground(SystemStarts.REASON_ALWAYS_ON))
        assertFalse(SystemStarts.owesForeground("nope"))
    }

    @Test
    fun aMissingIntentWinsOverAReceiverAction() {
        assertEquals(
            SystemStarts.REASON_RESTART,
            SystemStarts.systemStartReason(SystemStarts.ACTION_BOOT, intentPresent = false),
        )
    }

    @Test
    fun theSwitchEnablesOrDisablesBothReceiversTogether() {
        assertEquals(
            listOf(SystemStartReceiver.Boot, SystemStartReceiver.PackageReplaced),
            SystemStarts.receivers,
        )
        assertEquals(ComponentSetting.Enabled, SystemStarts.componentSetting(true))
        assertEquals(ComponentSetting.Disabled, SystemStarts.componentSetting(false))
    }

    @Test
    fun startWithSystemIsOnOnlyWhenEveryReceiverIsEnabled() {
        val both = listOf(ComponentSetting.Enabled, ComponentSetting.Enabled)
        assertTrue(SystemStarts.enabled(both))
        assertFalse(SystemStarts.enabled(emptyList()))
        assertFalse(SystemStarts.enabled(listOf(ComponentSetting.Enabled)))
        assertFalse(
            SystemStarts.enabled(listOf(ComponentSetting.Enabled, ComponentSetting.Disabled)),
        )
        assertFalse(
            SystemStarts.enabled(listOf(ComponentSetting.Enabled, ComponentSetting.Default)),
        )
        assertFalse(
            SystemStarts.enabled(listOf(ComponentSetting.Default, ComponentSetting.Default)),
        )
        assertFalse(
            SystemStarts.enabled(
                listOf(ComponentSetting.Enabled, ComponentSetting.Enabled, ComponentSetting.Enabled),
            ),
        )
    }
}
