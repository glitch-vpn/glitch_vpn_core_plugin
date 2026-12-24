package com.glitch_vpn.core

import android.app.ActivityManager
import android.app.Application
import android.app.ApplicationExitInfo
import android.app.Notification
import android.app.NotificationManager
import android.content.ContentProvider
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.database.Cursor
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.util.Log
import androidx.core.content.ContextCompat

/**
 * Whether the service is what a dead process left, its notification still up.
 *
 * A dying process closes its tunnel first. Android's VPN code then unbinds the
 * service, which detaches it from the process before the death is handled: the
 * service is neither restarted nor removed and stays in the foreground. The
 * service's own binding prevents that while it holds a tunnel; this is for a
 * death it does not cover, the moment before that binding among them.
 *
 * A service Android will restart has no notification, since scheduling the
 * restart cancels it. One that is coming up over a leftover is listed with its
 * process before it is created here. [servicePids] are the listed ones: Android
 * 7 lists a service no process holds, with pid 0, and later versions do not.
 *
 * The notification comes first: it is one cheap question, and [createdHere]
 * loads the core with the service's class.
 */
internal fun isServiceLeftBehind(
    notificationShown: () -> Boolean,
    createdHere: () -> Boolean,
    servicePids: () -> List<Int>,
): Boolean = notificationShown() && !createdHere() && servicePids().all { it == 0 }

/**
 * Whether an active notification is the service's own. The app's others can
 * carry the same id under a tag, or without one and not in the foreground.
 */
internal fun isServiceNotification(id: Int, tag: String?, flags: Int): Boolean =
    id == GlitchVpnService.NOTIF_ID && tag == null && flags and Notification.FLAG_FOREGROUND_SERVICE != 0

internal const val RESTART_DUE_MS = 60_000L

/** Android lists a restart for up to 11 seconds before it makes it. */
internal const val LOOK_AGAIN_MS = 12_000L

@androidx.annotation.RequiresApi(Build.VERSION_CODES.R)
private fun exitsOfThisProcess(ctx: Context): List<ApplicationExitInfo> {
    val manager = ctx.getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager
    val process = Application.getProcessName()
    // Filtering by pid in Android would hide a later process that ran without a session.
    return manager.getHistoricalProcessExitReasons(null, 0, 16).filter { it.processName == process }
}

/** Below Android 11 nothing tells when a process died. A later process can reuse the pid: the first exit is the owner's. */
internal fun diedWithinMinute(ctx: Context, owner: PluginPrefs.Owner): Boolean {
    if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) return true
    val death = exitsOfThisProcess(ctx).lastOrNull { it.pid == owner.pid && it.timestamp >= owner.since }
    return death != null && System.currentTimeMillis() - death.timestamp in 0..RESTART_DUE_MS
}

@androidx.annotation.RequiresApi(Build.VERSION_CODES.R)
internal fun isRestartDropped(
    owner: PluginPrefs.Owner,
    exit: ApplicationExitInfo?,
    now: Long,
    deviceUpMs: Long,
    updatedAt: Long,
): Boolean {
    if (exit == null || exit.pid != owner.pid || exit.timestamp < owner.since || updatedAt > owner.since) return false
    if (now - exit.timestamp !in 0..minOf(RESTART_DUE_MS, deviceUpMs)) return false
    return when (exit.reason) {
        ApplicationExitInfo.REASON_SIGNALED, ApplicationExitInfo.REASON_LOW_MEMORY,
        ApplicationExitInfo.REASON_CRASH, ApplicationExitInfo.REASON_CRASH_NATIVE,
        ApplicationExitInfo.REASON_ANR, ApplicationExitInfo.REASON_EXCESSIVE_RESOURCE_USAGE,
        ApplicationExitInfo.REASON_DEPENDENCY_DIED, ApplicationExitInfo.REASON_FREEZER,
        ApplicationExitInfo.REASON_OTHER -> true
        else -> false
    }
}

/**
 * Puts right, when the app's process starts, what the death of the one before
 * did to the service, whatever started this one: the app, its tile, a receiver
 * or background work. A service left behind is stopped: Android refuses an
 * app's cancel of a foreground service's notification. A restart Android
 * dropped is asked for again. Serves no data.
 */
class LeftoverServiceCheck : ContentProvider() {
    internal var worker = java.util.concurrent.Executor { task -> Thread(task, "LeftoverService").start() }

    override fun onCreate(): Boolean {
        val app = context?.applicationContext ?: return false
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) return true
        // Wait for attachment before asking which services are coming up.
        val main = Handler(Looper.getMainLooper())
        main.post { worker.execute { check(app, main) } }
        return true
    }

    private fun check(app: Context, main: Handler, again: Boolean = false) {
        val shown = try {
            notificationShown(app)
        } catch (e: RuntimeException) {
            Log.w("LeftoverService", "Notification unavailable: ${e.message}")
            false
        }
        var owner: PluginPrefs.Owner? = null
        try {
            val pids by lazy { servicePids(app) }
            val leftover = isServiceLeftBehind({ shown }, { GlitchVpnService.isCreated }, { pids })
            if (leftover) {
                main.post {
                    try {
                        if (!GlitchVpnService.isCreated) app.stopService(Intent(app, GlitchVpnService::class.java))
                    } catch (e: RuntimeException) {
                        Log.w("LeftoverService", "Service not stopped: ${e.message}")
                    }
                }
            }
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) return
            if (!PluginPrefs.hasPreviousSession(app)) return
            // A zero pid can still be a scheduled restart. Leave Android its turn,
            // and the record on disk: this process can die before that restart.
            // Android can still stop the service as idle: look once more.
            if (!leftover && pids.isNotEmpty()) {
                if (!again) main.postDelayed({ worker.execute { check(app, main, again = true) } }, LOOK_AGAIN_MS)
                return
            }
            owner = PluginPrefs.claimPreviousSession(app) ?: return
            if (!restartDue(app, owner)) {
                PluginPrefs.retire(owner)
                return
            }
            main.post { restart(app, owner) }
        } catch (e: RuntimeException) {
            owner?.let(PluginPrefs::retire)
            Log.w("LeftoverService", "Restart not checked: ${e.message}")
        }
    }

    private fun restart(app: Context, owner: PluginPrefs.Owner) {
        if (!PluginPrefs.stillPending(owner)) return
        try {
            Log.i("LeftoverService", "Android dropped the service's restart: asking for it")
            val intent = Intent(app, GlitchVpnService::class.java).setAction(SystemStarts.ACTION_RESTART)
            ContextCompat.startForegroundService(app, intent)
        } catch (e: RuntimeException) {
            PluginPrefs.retire(owner)
            Log.w("LeftoverService", "Restart refused: ${e.message}")
        }
    }

    private fun notificationShown(app: Context): Boolean {
        val manager = app.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        return manager.activeNotifications.any { isServiceNotification(it.id, it.tag, it.notification.flags) }
    }

    @Suppress("DEPRECATION")
    private fun servicePids(app: Context): List<Int> {
        val manager = app.getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager
        return manager.getRunningServices(Int.MAX_VALUE)
            .filter { it.service.packageName == app.packageName && it.service.className == GlitchVpnService::class.java.name }
            .map { it.pid }
    }

    @androidx.annotation.RequiresApi(Build.VERSION_CODES.R)
    @Suppress("DEPRECATION")
    private fun restartDue(app: Context, owner: PluginPrefs.Owner): Boolean {
        if (!diedWithinMinute(app, owner)) return false
        val exit = exitsOfThisProcess(app).firstOrNull()
        val updated = app.packageManager.getPackageInfo(app.packageName, 0).lastUpdateTime
        return isRestartDropped(owner, exit, System.currentTimeMillis(), SystemClock.elapsedRealtime(), updated)
    }

    override fun query(uri: Uri, projection: Array<String>?, selection: String?, args: Array<String>?, order: String?): Cursor? = null
    override fun getType(uri: Uri): String? = null
    override fun insert(uri: Uri, values: ContentValues?): Uri? = null
    override fun delete(uri: Uri, selection: String?, args: Array<String>?): Int = 0
    override fun update(uri: Uri, values: ContentValues?, selection: String?, args: Array<String>?): Int = 0
}
