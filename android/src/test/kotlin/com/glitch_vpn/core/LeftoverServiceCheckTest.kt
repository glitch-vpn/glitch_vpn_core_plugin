package com.glitch_vpn.core

import android.app.ActivityManager
import android.app.Application
import android.app.ApplicationExitInfo
import android.app.Notification
import android.app.NotificationManager
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.pm.PackageInfo
import android.os.Build
import android.service.notification.StatusBarNotification
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue
import org.mockito.Mockito
import org.mockito.Mockito.any
import org.mockito.Mockito.doAnswer
import org.mockito.Mockito.doReturn
import org.mockito.Mockito.mock

internal class LeftoverServiceCheckTest {
    private val rig = ServiceRig()
    private val application = Mockito.mockStatic(Application::class.java)
    private val owner = rig.pid
    private var exits = emptyList<ApplicationExitInfo>()
    private var services = emptyList<ActivityManager.RunningServiceInfo>()
    private var historyReads = 0
    private var serviceReads = 0
    private var refused = false
    private var leftover = false
    private var requested = 0

    init {
        application.`when`<String> { Application.getProcessName() }.thenReturn("app.example")
        rig.pass(120_000)
        rig.runOn(Build.VERSION_CODES.R)
    }

    @AfterTest
    fun close() {
        application.close()
        rig.close()
    }

    private fun death(started: Boolean = true) {
        rig.Engine("interface").show().apply { openTunnel(); phase("connected") }
        rig.die(started)
        exits = listOf(exit())
    }

    private fun exit(
        pid: Int = owner,
        reason: Int = ApplicationExitInfo.REASON_SIGNALED,
        name: String = "app.example",
        age: Long = 0,
    ): ApplicationExitInfo {
        val timestamp = System.currentTimeMillis() - age
        return mock(ApplicationExitInfo::class.java) {
            when (it.method.name) {
                "getTimestamp" -> timestamp
                "getPid" -> pid
                "getProcessName" -> name
                "getReason" -> reason
                else -> null
            }
        }
    }

    private var background: (() -> Unit)? = null

    private fun answerForAndroid() {
        val activities = mock(ActivityManager::class.java) {
            when (it.method.name) {
                "getRunningServices" -> { serviceReads++; services }
                "getHistoricalProcessExitReasons" -> {
                    historyReads++
                    assertEquals(0, it.getArgument<Int>(1))
                    assertTrue(it.getArgument<Int>(2) in 1..32)
                    exits
                }
                else -> null
            }
        }
        doReturn(activities).`when`(rig.service).getSystemService(Context.ACTIVITY_SERVICE)
    }

    private fun restart(): Long? {
        answerForAndroid()
        return rig.restart()
    }

    private fun checkProcess(notificationFails: Boolean = false, beforeDispatch: () -> Unit = {}) {
        val app = rig.service
        doReturn(app).`when`(app).applicationContext
        answerForAndroid()
        val notifications = app.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        doAnswer {
            if (notificationFails) throw SecurityException()
            if (leftover) {
                val notice = Notification().apply { flags = Notification.FLAG_FOREGROUND_SERVICE }
                arrayOf(mock(StatusBarNotification::class.java) { call ->
                    when (call.method.name) {
                        "getNotification" -> notice
                        "getId" -> GlitchVpnService.NOTIF_ID
                        else -> null
                    }
                })
            } else emptyArray<StatusBarNotification>()
        }.`when`(notifications).activeNotifications
        val packages = app.packageManager
        @Suppress("DEPRECATION")
        doReturn(PackageInfo()).`when`(packages).getPackageInfo("app.example", 0)
        doAnswer {
            val intent = it.getArgument<Intent>(0)
            assertEquals(SystemStarts.ACTION_RESTART, intent.action)
            requested++
            if (refused) throw IllegalStateException()
            if (!GlitchVpnService.isCreated) app.onCreate()
            rig.startEngine("restart")
            app.onStartCommand(intent, 0, 1)
            null
        }.`when`(app).startForegroundService(any())
        val provider = Mockito.spy(LeftoverServiceCheck())
        doReturn(app).`when`(provider).context
        background = null
        provider.worker = java.util.concurrent.Executor { background = it::run }
        val reads = serviceReads
        assertTrue(provider.onCreate())
        rig.runPosted()
        assertEquals(reads, serviceReads)
        assertNotNull(background).also { background = null }.invoke()
        beforeDispatch()
        rig.runPosted()
    }

    @Test
    fun theProviderDispatchesTheOwnersRestartThroughTheService() {
        death()
        exits = listOf(
            exit(name = "app.example:worker", pid = owner + 10),
            exit(),
            exit(reason = ApplicationExitInfo.REASON_USER_REQUESTED),
        )
        checkProcess()
        assertEquals(1, requested)
        assertTrue(GlitchVpnService.isRestart(assertNotNull(rig.attempt())))
        Mockito.verify(rig.service).startForeground(Mockito.anyInt(), any())
        val start = rig.engines.last()
        start.openTunnel(rig.attempt())
        assertNotNull(start.session)
        rig.die()
        assertNull(restart())
    }

    @Test
    fun aServiceStoppedAsIdleInTheNextProcessLeavesTheClaimForTheCheck() {
        death()
        rig.service.onDestroy()
        checkProcess()
        assertEquals(1, requested)
        assertNotNull(rig.attempt())
    }

    @Test
    fun aServiceStoppedAsIdleAfterTheCheckLeavesTheRequestStanding() {
        death()
        checkProcess { rig.service.onDestroy() }
        assertEquals(1, requested)
        assertNotNull(rig.attempt())
    }

    @Test
    fun aDisconnectAfterTheIdleStopStillEndsTheClaim() {
        death()
        rig.service.onDestroy()
        GlitchVpnService.disconnectFromQuickAction(rig.service)
        checkProcess()
        assertEquals(0, requested)
        assertNull(restart())
    }

    @Test
    fun theProviderStopsALeftoverBeforeAskingForTheOwnersRestart() {
        death(started = false)
        leftover = true
        doReturn(true).`when`(rig.service).stopService(any())
        checkProcess()
        Mockito.inOrder(rig.service).apply {
            verify(rig.service).stopService(any())
            verify(rig.service).startForegroundService(any())
        }
        assertNotNull(rig.attempt())
    }

    @Test
    fun aZeroPidWithTheUncancelledNotificationIsALeftover() {
        death(started = false)
        leftover = true
        listService(0)
        doReturn(true).`when`(rig.service).stopService(any())
        checkProcess()
        Mockito.verify(rig.service).stopService(any())
        assertNotNull(rig.attempt())
    }

    @Test
    fun aQuickDisconnectBeforeServiceCreationCancelsTheRestart() {
        death(started = false)
        checkProcess { GlitchVpnService.disconnectFromQuickAction(rig.service) }
        assertEquals(0, requested)
        rig.service.onCreate()
        assertNull(restart())
    }

    @Test
    fun aLegacyRecordHasNoOwner() {
        rig.storedSession("wanted")
        exits = listOf(exit())
        checkProcess()
        assertEquals(0, historyReads)
        assertNull(restart())
    }

    @Test
    fun aReusedPidCannotLeaveTheOldClaimForTheNextProcess() {
        death()
        rig.pid = owner
        checkProcess()
        rig.die()
        exits = listOf(exit())
        checkProcess()
        assertEquals(0, requested)
    }

    @Test
    fun aNotificationQueryFailureDoesNotHideTheDeath() {
        death()
        checkProcess(notificationFails = true)
        assertNotNull(rig.attempt())
    }

    @Test
    fun aDifferentProcessCannotVouchForTheOwnerEvenWithTheSamePid() {
        death()
        exits = listOf(exit(name = "app.example:worker"))
        checkProcess()
        assertEquals(0, requested)
    }

    @Test
    fun aMoreRecentDeathOfAnIdleProcessHidesTheOwnersDeath() {
        death()
        exits = listOf(exit(pid = owner + 1), exit())
        checkProcess()
        assertEquals(0, requested)
        assertNull(restart())
    }

    @Test
    fun theLatestExitOfThisProcessWinsEvenWhenAnOlderOneWouldAllowRecovery() {
        death()
        exits = listOf(exit(reason = ApplicationExitInfo.REASON_USER_REQUESTED), exit())
        checkProcess()
        assertEquals(0, requested)
    }

    @Test
    fun anIdleProcessCannotPassAClaimToTheOneAfterIt() {
        death()
        exits = emptyList()
        checkProcess()
        val idle = rig.pid
        rig.die()
        exits = listOf(exit(pid = idle))
        checkProcess()
        assertEquals(1, historyReads)
        assertEquals(0, requested)
        assertNull(restart())
    }

    @Test
    fun belowAndroid11TheCheckDoesNotReadSessionPreferencesOrHistory() {
        death()
        rig.runOn(29)
        Mockito.clearInvocations(rig.service)
        checkProcess()
        Mockito.verify(rig.service, Mockito.never()).getSharedPreferences(any(), Mockito.anyInt())
        assertEquals(0, historyReads)
        assertEquals(0, serviceReads)
        assertNotNull(restart())
    }

    @Test
    fun withNothingWantedTheCheckNeverEnumeratesServicesOrHistory() {
        checkProcess()
        assertEquals(0, serviceReads)
        assertEquals(0, historyReads)
    }

    private fun listService(pid: Int) {
        val component = mock(ComponentName::class.java)
        doReturn("app.example").`when`(component).packageName
        doReturn(GlitchVpnService::class.java.name).`when`(component).className
        services = listOf(ActivityManager.RunningServiceInfo().apply {
            service = component
            this.pid = pid
        })
    }

    @Test
    fun aListedServiceComingUpIsLeftToAndroid() {
        death()
        listService(rig.pid)
        checkProcess()
        assertEquals(0, historyReads)
        assertEquals(0, requested)
        assertNotNull(restart())
    }

    @Test
    fun aListedRestartEvenWithoutAPidIsLeftToAndroid() {
        death()
        listService(0)
        checkProcess()
        assertEquals(0, historyReads)
        assertEquals(0, requested)
        assertNotNull(restart())
    }

    @Test
    fun aProcessThatDiesBeforeAndroidsListedRestartLeavesItTheClaim() {
        death()
        listService(0)
        checkProcess()
        rig.die()
        assertNotNull(restart())
    }

    @Test
    fun aListedRestartAndroidThenDropsIsAskedForOnce() {
        death()
        listService(0)
        checkProcess()
        rig.service.onDestroy()
        services = emptyList()
        rig.pass(LOOK_AGAIN_MS)
        assertNotNull(background).invoke()
        rig.runPosted()
        assertEquals(1, requested)
        assertNotNull(rig.attempt())
    }

    @Test
    fun theSecondLookLeavesARestartThatCameAlone() {
        death()
        listService(0)
        checkProcess()
        assertNotNull(restart())
        services = emptyList()
        rig.pass(LOOK_AGAIN_MS)
        assertNotNull(background).invoke()
        rig.runPosted()
        assertEquals(0, requested)
    }

    @Test
    fun aRestartAndroidDeliversLongAfterTheDeathOpensNothing() {
        rig.storedSession("$owner:0:${rig.bootCount}")
        rig.die()
        exits = listOf(exit(age = RESTART_DUE_MS + 1_000))
        assertNull(restart())
    }

    @Test
    fun aLaterProcessWithTheOwnersPidDoesNotRenewAnOldClaim() {
        rig.storedSession("$owner:0:${rig.bootCount}")
        rig.die()
        exits = listOf(exit(), exit(age = 3 * 24 * 3_600_000L))
        checkProcess()
        assertEquals(0, requested)
        rig.storedSession("$owner:0:${rig.bootCount}")
        rig.die()
        assertNull(restart())
    }

    @Test
    fun aClaimEndsWithTheBootItWasMadeIn() {
        death()
        rig.bootCount++
        checkProcess()
        assertEquals(0, requested)
        assertNull(restart())
    }

    @Test
    fun aListedRestartAndroidThenDropsIsNotAskedForAfterAnIdleProcess() {
        death()
        listService(0)
        checkProcess()
        val idle = rig.pid
        rig.die()
        services = emptyList()
        exits = listOf(exit(pid = idle), exit())
        checkProcess()
        assertEquals(0, requested)
        assertNull(restart())
    }

    @Test
    fun theProviderLeavesTheSessionOpenedDuringTheCheckAlone() {
        death()
        checkProcess { rig.Engine("interface").show().openTunnel() }
        assertEquals(0, requested)
        val opener = rig.pid
        rig.die()
        exits = listOf(exit(pid = opener))
        assertNotNull(restart())
    }

    @Test
    fun theNextProcessCannotUseAClaimWhileTheRequestIsInFlight() {
        death()
        checkProcess { rig.die() }
        assertEquals(0, requested)
        assertNull(restart())
    }

    @Test
    fun aForegroundRefusalEndsTheClaim() {
        death()
        refused = true
        checkProcess()
        assertEquals(1, requested)
        assertNull(restart())
        assertFalse(GlitchVpnService.inForeground)
    }

    @Test
    fun aDisconnectBetweenTheCheckAndTheRequestEndsBothRestarts() {
        death()
        checkProcess { GlitchVpnService.disconnectFromQuickAction(rig.service) }
        assertEquals(0, requested)
        assertNull(restart())
    }

    @Test
    fun aRealStickyStartCanWinWhileTheRequestIsQueued() {
        death()
        var attempt: Long? = null
        checkProcess { attempt = restart() }
        assertEquals(0, requested)
        assertEquals(assertNotNull(attempt), rig.attempt())
    }
}
