package com.glitch_vpn.core

/**
 * The resolvers Android is told. A blank list is the tunnel's own v4 resolver,
 * never a public one: with Private DNS on Automatic, Android speaks encrypted
 * DNS with a resolver it knows, and the tunnel's fake addresses never answer.
 * The core is still given the caller's resolver to ask.
 */
internal fun interfaceDns(given: Array<String>?): List<String> {
    val servers = given?.map { it.trim() }?.filter { it.isNotEmpty() }.orEmpty()
    return servers.ifEmpty { listOf("198.18.0.2") }
}

/** A notification left in the shade after the process died, with no session under it. */
internal fun idleNotificationShouldGo(sessionHeld: Boolean, foreground: Boolean): Boolean =
    !sessionHeld && !foreground
