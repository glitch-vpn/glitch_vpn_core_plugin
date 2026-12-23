package com.glitch_vpn.core

import android.app.ActivityManager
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
import android.util.Log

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

/**
 * Stops a service left behind when the app's process starts, whatever started
 * it: the app, its tile, a receiver or background work. Android refuses an
 * app's cancel of a foreground service's notification, so the service has to
 * stop. Serves no data.
 */
class LeftoverServiceCheck : ContentProvider() {
    override fun onCreate(): Boolean {
        val app = context?.applicationContext ?: return false
        // getActiveNotifications is Android 6's.
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) return true
        // Posted, so it runs once the process is attached: a service this
        // process was started for is listed by then.
        Handler(Looper.getMainLooper()).post {
            try {
                if (isServiceLeftBehind({ notificationShown(app) }, { GlitchVpnService.isCreated }, { servicePids(app) })) {
                    app.stopService(Intent(app, GlitchVpnService::class.java))
                }
            } catch (e: RuntimeException) {
                Log.w("LeftoverService", "not checked: ${e.message}")
            }
        }
        return true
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

    override fun query(uri: Uri, projection: Array<String>?, selection: String?, args: Array<String>?, order: String?): Cursor? = null
    override fun getType(uri: Uri): String? = null
    override fun insert(uri: Uri, values: ContentValues?): Uri? = null
    override fun delete(uri: Uri, selection: String?, args: Array<String>?): Int = 0
    override fun update(uri: Uri, values: ContentValues?, selection: String?, args: Array<String>?): Int = 0
}
