package com.glitch_vpn.core

/**
 * What an interface is built from. Two equal values need one interface, so a
 * session that replaces another with the same value takes over its descriptor.
 *
 * The session's name also goes into the `Builder` and is not here: it labels
 * the VPN in the system's settings and changes nothing an app's traffic meets.
 */
internal data class TunnelInterface(
    val addresses: List<String>,
    val routes: List<String>,
    val dnsServers: List<String>,
    val mtu: Int,
    val apps: AppRouting,
)
