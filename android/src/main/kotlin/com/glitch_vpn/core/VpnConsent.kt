package com.glitch_vpn.core

/**
 * This app's own `android:activate_vpn` op, read with no side effect.
 *
 * [MODE_ALLOWED] is AppOpsManager.MODE_ALLOWED. Any other mode is not
 * granted. The caller answers null when the op cannot be read.
 */
internal object VpnConsent {
    const val OP = "android:activate_vpn"
    const val MODE_ALLOWED = 0

    fun granted(mode: Int): Boolean = mode == MODE_ALLOWED
}
