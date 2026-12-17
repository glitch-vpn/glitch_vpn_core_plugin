package com.glitch_vpn.core

/**
 * The apps a tunnel is for: the listed ones only when [onlyListed], otherwise
 * every app but the listed ones. A builder takes either kind, never both.
 *
 * Android turns packages into uids once, when the interface is established. The
 * uid beside each package, null for one this app does not see, makes an app
 * installed since then a different value.
 */
internal data class AppRouting(val onlyListed: Boolean, val uids: Map<String, Int?>)

/**
 * The split-tunnel choice, made so that this process never enters its own tun, where the
 * engine's connection to its server would loop. Android accepts a package that is not
 * installed without adding any rule for it, and a whitelist that adds no app leaves the tun
 * with no app rule, so such a whitelist falls back to excluding this package.
 */
internal fun appRouting(
    splitType: String?,
    apps: List<String>,
    ownPackage: String,
    uidOf: (packageName: String) -> Int?,
): AppRouting {
    val others = apps.filter { it != ownPackage }
    if (splitType.isWhitelist()) {
        val installed = others.associateWith(uidOf).filterValues { it != null }
        if (installed.isNotEmpty()) return AppRouting(onlyListed = true, installed)
    }
    val excluded = if (splitType?.lowercase() == "blacklist") others else emptyList()
    return AppRouting(onlyListed = false, (listOf(ownPackage) + excluded).associateWith(uidOf))
}

internal fun String?.isWhitelist() = this?.lowercase() == "whitelist"
