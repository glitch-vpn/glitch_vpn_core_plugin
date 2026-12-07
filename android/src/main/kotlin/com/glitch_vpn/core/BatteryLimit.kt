package com.glitch_vpn.core

/**
 * How Android is limiting this app, in the order the two reads apply.
 *
 * An exemption wins. [backgroundRestricted] is ActivityManager's flag, and
 * the caller passes false below API 28, where that flag does not exist.
 */
internal object BatteryLimit {
    const val UNRESTRICTED = "unrestricted"
    const val RESTRICTED = "restricted"
    const val OPTIMIZED = "optimized"

    fun of(ignoringOptimizations: Boolean, backgroundRestricted: Boolean): String = when {
        ignoringOptimizations -> UNRESTRICTED
        backgroundRestricted -> RESTRICTED
        else -> OPTIMIZED
    }
}
