package com.glitch_vpn.core

import java.io.Closeable

/** The package rules applied to the builder and the UIDs Android resolves them to. */
internal data class AppRouting(val onlyListed: Boolean, val uids: Map<String, Int>) {
    fun <Descriptor : Closeable> establish(
        currentRouting: () -> AppRouting,
        addRule: (String, Boolean) -> Unit,
        open: () -> Descriptor?,
    ): Descriptor? {
        for (app in uids.keys) addRule(app, onlyListed)
        check(currentRouting() == this) { "App routing changed before TUN establishment" }
        val descriptor = open() ?: return null
        try {
            check(currentRouting() == this) { "App routing changed during TUN establishment" }
        } catch (failure: Throwable) {
            try { descriptor.close() } catch (closing: Exception) { failure.addSuppressed(closing) }
            throw failure
        }
        return descriptor
    }
}

/** Keep the VPN process out of its own tunnel, including packages that share its UID. */
internal fun appRouting(
    splitType: String?,
    apps: List<String>,
    ownPackage: String,
    uidOf: (packageName: String) -> Int?,
): AppRouting {
    val ownUid = checkNotNull(uidOf(ownPackage)) { "The VPN application's UID is unavailable" }
    val ownExclusion = mapOf(ownPackage to ownUid)
    val mode = splitType?.lowercase()
    if (mode != "whitelist" && mode != "blacklist") {
        return AppRouting(onlyListed = false, ownExclusion)
    }

    val installed = buildMap {
        for (app in apps) {
            if (app != ownPackage) uidOf(app)?.let { put(app, it) }
        }
    }
    if (mode == "blacklist") return AppRouting(onlyListed = false, ownExclusion + installed)

    val allowed = installed.filterValues { it != ownUid }
    // An empty allowlist would also route our own app into the tunnel.
    return if (allowed.isNotEmpty()) AppRouting(onlyListed = true, allowed)
    else AppRouting(onlyListed = false, ownExclusion)
}

internal fun String?.isWhitelist() = this?.lowercase() == "whitelist"
