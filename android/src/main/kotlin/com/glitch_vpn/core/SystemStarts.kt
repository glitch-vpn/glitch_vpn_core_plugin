package com.glitch_vpn.core

/**
 * Which system starts the plugin accepts, and whether the receivers that
 * deliver them are switched on.
 *
 * A missing intent is Android restarting a sticky service after the process
 * died. Boot and a replaced package are the two receivers. A quick action is
 * the app's own native code, a settings tile say. Any other start the system
 * delivers, always-on included, stays always-on.
 *
 * The receivers are disabled in the manifest, so a component left at the
 * default is off. The switch is on only when every receiver is enabled.
 */
internal enum class SystemStartReceiver { Boot, PackageReplaced }

internal enum class ComponentSetting { Enabled, Disabled, Default }

internal object SystemStarts {
    const val ACTION_BOOT = "com.glitch_vpn.core.ACTION_SYSTEM_BOOT"
    const val ACTION_PACKAGE_REPLACED = "com.glitch_vpn.core.ACTION_SYSTEM_PACKAGE_REPLACED"

    const val REASON_BOOT = "boot"
    const val REASON_UPDATE = "update"
    const val REASON_RESTART = "restart"
    const val REASON_ALWAYS_ON = "alwaysOn"
    const val REASON_QUICK_ACTION = "quickAction"

    val receivers: List<SystemStartReceiver> = listOf(
        SystemStartReceiver.Boot,
        SystemStartReceiver.PackageReplaced,
    )

    fun systemStartReason(action: String?, intentPresent: Boolean): String = when {
        !intentPresent -> REASON_RESTART
        action == ACTION_BOOT -> REASON_BOOT
        action == ACTION_PACKAGE_REPLACED -> REASON_UPDATE
        action == GlitchVpnService.ACTION_QUICK_START -> REASON_QUICK_ACTION
        else -> REASON_ALWAYS_ON
    }

    /** Boot and package-replace arrive as a foreground start from a receiver. */
    fun fromReceiver(reason: String): Boolean =
        reason == REASON_BOOT || reason == REASON_UPDATE

    fun componentSetting(on: Boolean): ComponentSetting =
        if (on) ComponentSetting.Enabled else ComponentSetting.Disabled

    fun enabled(states: List<ComponentSetting>): Boolean =
        states.size == receivers.size && states.all { it == ComponentSetting.Enabled }
}
