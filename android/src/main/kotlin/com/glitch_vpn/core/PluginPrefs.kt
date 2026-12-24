package com.glitch_vpn.core

import android.content.Context
import android.content.SharedPreferences
import android.os.Build
import android.os.Process
import android.provider.Settings
import android.util.Log

/**
 * What the service needs with no app running: the app's system-start
 * handler, its disconnect handler, the notification's last words, and whether
 * its session is wanted, for the restart Android makes after the process died.
 */
internal object PluginPrefs {
    private const val TAG = "GlitchVpnService"
    private const val FILE = "glitch_vpn_core"
    private const val KEY_SYSTEM_START_HANDLE = "systemStartHandle"
    private const val KEY_DISCONNECT_PRESSED_HANDLE = "disconnectPressedHandle"
    private const val KEY_SESSION = "session"
    private const val SESSION_FILE = "glitch_vpn_core_session"
    private const val SESSION_RESTARTED = "restarted"
    private const val KEY_TEXTS_PREFIX = "notification."

    private fun prefs(ctx: Context): SharedPreferences =
        ctx.getSharedPreferences(FILE, Context.MODE_PRIVATE)

    /** The Dart callback handle of the app's system-start handler, or null. */
    fun systemStartHandle(ctx: Context): Long? {
        val p = prefs(ctx)
        return if (p.contains(KEY_SYSTEM_START_HANDLE)) p.getLong(KEY_SYSTEM_START_HANDLE, 0L) else null
    }

    fun setSystemStartHandle(ctx: Context, handle: Long?) {
        prefs(ctx).edit().apply {
            if (handle == null) remove(KEY_SYSTEM_START_HANDLE) else putLong(KEY_SYSTEM_START_HANDLE, handle)
        }.apply()
    }

    /** The Dart callback handle of the app's disconnect handler, or null. */
    fun disconnectPressedHandle(ctx: Context): Long? {
        val p = prefs(ctx)
        return if (p.contains(KEY_DISCONNECT_PRESSED_HANDLE)) p.getLong(KEY_DISCONNECT_PRESSED_HANDLE, 0L) else null
    }

    fun setDisconnectPressedHandle(ctx: Context, handle: Long?) {
        prefs(ctx).edit().apply {
            if (handle == null) remove(KEY_DISCONNECT_PRESSED_HANDLE) else putLong(KEY_DISCONNECT_PRESSED_HANDLE, handle)
        }.apply()
    }

    data class Owner(val pid: Int, val since: Long)

    // Once the next process has seen the claim, only that process can use it.
    // Android can still deliver its sticky start while exit history is being read.
    private var pending: Owner? = null
    private var opening = false
    private var writtenHere = false

    private fun session(ctx: Context) =
        ctx.getSharedPreferences(SESSION_FILE, Context.MODE_PRIVATE).getString(KEY_SESSION, null)

    private fun previousOwner(ctx: Context): Owner? {
        val value = session(ctx) ?: return null
        val parts = value.split(':').map { it.toLongOrNull() ?: return null }
        if (parts.size != 3 || parts[0] <= 0 || parts[2] != bootCount(ctx)) return null
        return Owner(parts[0].toInt(), parts[1])
    }

    private fun bootCount(ctx: Context) =
        Settings.Global.getInt(ctx.contentResolver, Settings.Global.BOOT_COUNT, 0).toLong()

    // Establishing a tunnel can fail or race a revoke on the binder thread.
    // Only arm a restart after the service holds what it was asked to open.
    @Synchronized
    fun openingSession() {
        opening = true
    }

    @Synchronized
    fun sessionHeld(ctx: Context) {
        if (opening) wantSession(ctx)
        opening = false
    }

    private fun wantSession(ctx: Context) {
        storeSession(ctx, "${Process.myPid()}:${System.currentTimeMillis()}:${bootCount(ctx)}")
    }

    @Synchronized
    fun forgetSession(ctx: Context) {
        opening = false
        storeSession(ctx, null)
    }

    /**
     * Ends the claim with the service, unless it is another process's. Android
     * can create the service in the process after a death only to stop it as
     * idle, and [LeftoverServiceCheck] has yet to use that claim.
     */
    @Synchronized
    fun serviceDestroyed(ctx: Context) {
        opening = false
        if (writtenHere && pending == null) storeSession(ctx, null)
    }

    @Synchronized
    fun hasPreviousSession(ctx: Context) = !writtenHere && previousOwner(ctx) != null

    @Synchronized
    fun claimPreviousSession(ctx: Context): Owner? {
        // The service can beat the provider to the record, or open a new one.
        if (writtenHere) return null
        val owner = previousOwner(ctx) ?: return null
        if (!storeSession(ctx, null) || owner.pid == Process.myPid()) return null
        pending = owner
        return owner
    }

    @Synchronized
    fun stillPending(owner: Owner) = pending === owner

    @Synchronized
    fun retire(owner: Owner) {
        if (pending === owner) pending = null
    }

    @Synchronized
    fun takeRestart(ctx: Context): Boolean {
        val owner = pending ?: (if (writtenHere) null else previousOwner(ctx)) ?: return false
        if (owner.pid == Process.myPid() || !diedWithinMinute(ctx, owner)) return false
        return storeSession(ctx, SESSION_RESTARTED)
    }

    /** The restarted session has lasted. One ended by hand meanwhile stays unwanted. */
    @Synchronized
    fun keepRestartedSession(ctx: Context) {
        if (session(ctx) == SESSION_RESTARTED) wantSession(ctx)
    }

    // A failed commit changes the in-memory value but can leave the old file
    // intact. Unlink just the restart record, keeping handlers and texts.
    private fun storeSession(ctx: Context, value: String?): Boolean {
        pending = null
        writtenHere = true
        val prefs = ctx.getSharedPreferences(SESSION_FILE, Context.MODE_PRIVATE)
        if (prefs.edit().putString(KEY_SESSION, value).commit()) return true
        Log.w(TAG, "Could not store the session")
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.N || !ctx.deleteSharedPreferences(SESSION_FILE)) {
            if (!prefs.edit().putString(KEY_SESSION, null).commit()) Log.w(TAG, "Could not remove the session")
        }
        return false
    }

    fun notificationTexts(ctx: Context): NotificationTexts? {
        val p = prefs(ctx)
        return NotificationTexts.fromMap(
            p.all.filterKeys { it.startsWith(KEY_TEXTS_PREFIX) }
                .mapKeys { it.key.removePrefix(KEY_TEXTS_PREFIX) }
        )
    }

    fun setNotificationTexts(ctx: Context, texts: NotificationTexts) {
        val bundle = texts.toBundle()
        prefs(ctx).edit().apply {
            for (key in bundle.keySet()) putString(KEY_TEXTS_PREFIX + key, bundle.getString(key))
        }.apply()
    }
}
