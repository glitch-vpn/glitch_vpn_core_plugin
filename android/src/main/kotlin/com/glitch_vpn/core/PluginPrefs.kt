package com.glitch_vpn.core

import android.content.Context
import android.content.SharedPreferences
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
    // Nothing is stored for a session that was ended by hand.
    private const val SESSION_WANTED = "wanted"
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

    /** A person or the system starts a session: Android may bring it back. */
    @Synchronized
    fun wantSession(ctx: Context) {
        storeSession(ctx, SESSION_WANTED)
    }

    /** Somebody ends the session, or it was taken away: Android's restart is to stop. */
    @Synchronized
    fun forgetSession(ctx: Context) {
        storeSession(ctx, null)
    }

    /**
     * Whether a restart after the process died may connect. One may: the next
     * has to wait for [keepRestartedSession]. False too when that could not be
     * written, or a process that dies at every start would be restarted
     * without end.
     */
    @Synchronized
    fun takeRestart(ctx: Context): Boolean =
        prefs(ctx).getString(KEY_SESSION, null) == SESSION_WANTED && storeSession(ctx, SESSION_RESTARTED)

    /** The restarted session has lasted. One ended by hand meanwhile stays unwanted. */
    @Synchronized
    fun keepRestartedSession(ctx: Context) {
        if (prefs(ctx).getString(KEY_SESSION, null) == SESSION_RESTARTED) storeSession(ctx, SESSION_WANTED)
    }

    // Not apply(): the process can die right after.
    private fun storeSession(ctx: Context, value: String?): Boolean {
        val stored = prefs(ctx).edit().putString(KEY_SESSION, value).commit()
        if (!stored) Log.w(TAG, "Could not store the session as $value")
        return stored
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
