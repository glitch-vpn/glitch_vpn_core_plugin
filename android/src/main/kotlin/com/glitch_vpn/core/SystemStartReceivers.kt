package com.glitch_vpn.core

import android.content.BroadcastReceiver
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.util.Log
import androidx.core.content.ContextCompat

private const val RECEIVER_TAG = "SystemStartReceivers"

/**
 * Disabled until the app turns start-with-system on. Not direct-boot aware:
 * the keystore stays locked until the first unlock, so the manifest listens
 * for BOOT_COMPLETED and not LOCKED_BOOT_COMPLETED.
 */
class BootCompletedReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent?) {
        if (intent?.action != Intent.ACTION_BOOT_COMPLETED) return
        startForegroundSystemStart(context, SystemStarts.ACTION_BOOT)
    }
}

/** The same switch as [BootCompletedReceiver]. Only the system sends this. */
class PackageReplacedReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent?) {
        if (intent?.action != Intent.ACTION_MY_PACKAGE_REPLACED) return
        startForegroundSystemStart(context, SystemStarts.ACTION_PACKAGE_REPLACED)
    }
}

// BOOT_COMPLETED and MY_PACKAGE_REPLACED each exempt one foreground start.
// Before Android 8 there is no startForegroundService; ContextCompat falls back.
// A refused start throws out of onReceive and kills the process: that is
// ForegroundServiceStartNotAllowedException (an IllegalStateException) or a
// SecurityException.
private fun startForegroundSystemStart(context: Context, action: String) {
    val intent = Intent(context, GlitchVpnService::class.java).apply { this.action = action }
    try {
        ContextCompat.startForegroundService(context, intent)
    } catch (e: IllegalStateException) {
        Log.w(RECEIVER_TAG, "system start refused: ${e.message}")
    } catch (e: SecurityException) {
        Log.w(RECEIVER_TAG, "system start refused: ${e.message}")
    }
}

internal object SystemStartComponents {
    private const val TAG = "SystemStartComponents"

    /** False when the package manager refuses a component. */
    fun setEnabled(context: Context, on: Boolean): Boolean {
        val pmState = when (SystemStarts.componentSetting(on)) {
            ComponentSetting.Enabled -> PackageManager.COMPONENT_ENABLED_STATE_ENABLED
            ComponentSetting.Disabled -> PackageManager.COMPONENT_ENABLED_STATE_DISABLED
            ComponentSetting.Default -> PackageManager.COMPONENT_ENABLED_STATE_DEFAULT
        }
        return try {
            val pm = context.packageManager
            for (receiver in SystemStarts.receivers) {
                pm.setComponentEnabledSetting(
                    componentName(context, receiver),
                    pmState,
                    PackageManager.DONT_KILL_APP,
                )
            }
            true
        } catch (t: Throwable) {
            Log.w(TAG, "setStartWithSystem: ${t.message}")
            false
        }
    }

    fun enabled(context: Context): Boolean {
        val pm = context.packageManager
        val states = SystemStarts.receivers.map { receiver ->
            val raw = try {
                pm.getComponentEnabledSetting(componentName(context, receiver))
            } catch (t: Throwable) {
                Log.w(TAG, "startWithSystem: ${t.message}")
                return false
            }
            when (raw) {
                PackageManager.COMPONENT_ENABLED_STATE_ENABLED -> ComponentSetting.Enabled
                PackageManager.COMPONENT_ENABLED_STATE_DEFAULT -> ComponentSetting.Default
                else -> ComponentSetting.Disabled
            }
        }
        return SystemStarts.enabled(states)
    }

    private fun componentName(context: Context, receiver: SystemStartReceiver): ComponentName =
        ComponentName(context, receiverClass(receiver))

    private fun receiverClass(receiver: SystemStartReceiver): Class<out BroadcastReceiver> =
        when (receiver) {
            SystemStartReceiver.Boot -> BootCompletedReceiver::class.java
            SystemStartReceiver.PackageReplaced -> PackageReplacedReceiver::class.java
        }
}
