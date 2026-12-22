package com.glitch_vpn.core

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
}
