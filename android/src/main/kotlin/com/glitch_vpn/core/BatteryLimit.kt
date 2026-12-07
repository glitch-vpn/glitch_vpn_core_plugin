package com.glitch_vpn.core

/**
 * How Android is limiting this app, in the order the reads apply.
 *
 * Below [DOZE_SDK] there is no Doze, so the state is unrestricted. An
 * exemption wins. [backgroundRestricted] is ActivityManager's flag, and
 * the caller passes false below API 28, where that flag does not exist.
 */
internal object BatteryLimit {
    const val UNRESTRICTED = "unrestricted"
    const val RESTRICTED = "restricted"
    const val OPTIMIZED = "optimized"
    const val DOZE_SDK = 23

    fun of(sdkInt: Int, ignoringOptimizations: Boolean, backgroundRestricted: Boolean): String =
        when {
            sdkInt < DOZE_SDK -> UNRESTRICTED
            ignoringOptimizations -> UNRESTRICTED
            backgroundRestricted -> RESTRICTED
            else -> OPTIMIZED
        }
}
