package com.glitch_vpn.core

import android.app.ApplicationExitInfo
import android.app.Notification
import kotlin.test.Test
import kotlin.test.assertFalse
import kotlin.test.assertTrue
import kotlin.test.fail

internal class LeftoverServiceTest {
    private fun leftBehind(shown: Boolean = true, createdHere: Boolean = false, pids: List<Int> = emptyList()) =
        isServiceLeftBehind({ shown }, { createdHere }, { pids })

    @Test
    fun aNotificationWithNoServiceListedIsLeftBehind() {
        assertTrue(leftBehind())
    }

    @Test
    fun aServiceAndroid7ListsWithoutAProcessIsLeftBehind() {
        assertTrue(leftBehind(pids = listOf(0)))
    }

    @Test
    fun aServiceWaitingForItsRestartIsNot() {
        assertFalse(leftBehind(shown = false))
        assertFalse(leftBehind(shown = false, pids = listOf(0)))
    }

    @Test
    fun aServiceComingUpOverALeftoverIsNot() {
        assertFalse(leftBehind(pids = listOf(4321)))
    }

    @Test
    fun aServiceCreatedHereIsNotWhateverAndroidLists() {
        assertFalse(leftBehind(createdHere = true))
    }

    @Test
    fun withoutANotificationNothingElseIsAsked() {
        assertFalse(isServiceLeftBehind({ false }, { fail("loads the core") }, { fail("asks for the services") }))
    }

    @Test
    fun theServicesNotificationIsItsOwn() {
        val flags = Notification.FLAG_FOREGROUND_SERVICE or Notification.FLAG_ONGOING_EVENT
        assertTrue(isServiceNotification(1, tag = null, flags = flags))
    }

    @Test
    fun anotherNotificationWithTheSameIdIsNot() {
        assertFalse(isServiceNotification(1, tag = "notice", flags = Notification.FLAG_AUTO_CANCEL))
        assertFalse(isServiceNotification(1, tag = "notice", flags = Notification.FLAG_FOREGROUND_SERVICE))
        assertFalse(isServiceNotification(1, tag = null, flags = Notification.FLAG_ONGOING_EVENT))
    }

    @Test
    fun aForegroundNotificationWithAnotherIdIsNot() {
        assertFalse(isServiceNotification(2, tag = null, flags = Notification.FLAG_FOREGROUND_SERVICE))
    }

    private val owner = PluginPrefs.Owner(1234, 10_000)
    private val now = 100_000L

    private fun dropped(
        reason: Int = ApplicationExitInfo.REASON_SIGNALED,
        agoMs: Long = 1_100,
        deviceUpMs: Long = 3_600_000,
        pid: Int = owner.pid,
        since: Long = owner.since,
        updated: Long = 0,
    ): Boolean {
        val exit = org.mockito.Mockito.mock(ApplicationExitInfo::class.java) {
            when (it.method.name) {
                "getReason" -> reason
                "getTimestamp" -> now - agoMs
                "getPid" -> pid
                else -> null
            }
        }
        return isRestartDropped(owner.copy(since = since), exit, now, deviceUpMs, updated)
    }

    @Test
    fun aRecentDeathOfTheOwnerAllowsOneRequest() {
        for (reason in listOf(
            ApplicationExitInfo.REASON_SIGNALED, ApplicationExitInfo.REASON_CRASH,
            ApplicationExitInfo.REASON_LOW_MEMORY, ApplicationExitInfo.REASON_OTHER,
        )) assertTrue(dropped(reason))
        assertTrue(dropped(agoMs = RESTART_DUE_MS))
    }

    @Test
    fun aProcessEndedByHandOrByAnUpdateIsOwedNoRestart() {
        for (reason in listOf(
            ApplicationExitInfo.REASON_USER_REQUESTED, ApplicationExitInfo.REASON_USER_STOPPED,
            ApplicationExitInfo.REASON_PACKAGE_STATE_CHANGE, ApplicationExitInfo.REASON_PACKAGE_UPDATED,
        )) assertFalse(dropped(reason))
        assertFalse(dropped(updated = owner.since + 1))
    }

    @Test
    fun anOldDeathOrAnUnknownOneIsOwedNoRestart() {
        assertFalse(dropped(agoMs = RESTART_DUE_MS + 1))
        assertFalse(dropped(agoMs = -1))
        assertFalse(dropped(ApplicationExitInfo.REASON_UNKNOWN))
        assertFalse(isRestartDropped(owner, null, now, now, 0))
    }

    @Test
    fun anUnrelatedDeathOrOneBeforeTheSessionCannotBringItBack() {
        assertFalse(dropped(pid = owner.pid + 1))
        assertFalse(dropped(since = now))
    }

    @Test
    fun aProcessThatEndedWithTheDeviceIsOwedNoRestart() {
        assertFalse(dropped(agoMs = 30_000, deviceUpMs = 20_000))
    }
}
