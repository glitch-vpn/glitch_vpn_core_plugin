package com.glitch_vpn.core

/**
 * Where the foreground service's session stands, read from any code in the app's
 * process through [GlitchVpnService.phase].
 *
 * [Idle] is no service. [Connecting] starts with the service's start and lasts
 * until the engine answers. [LinkLost] is a connected session whose link the
 * core reports down. [Disconnecting] is a stop asked and not yet done.
 */
enum class SessionPhase { Idle, Connecting, Connected, LinkLost, Disconnecting }

internal fun sessionPhase(
    foreground: Boolean,
    sessionHeld: Boolean,
    connected: Boolean,
    stopAsked: Boolean,
    link: EngineLink?,
): SessionPhase = when {
    stopAsked -> SessionPhase.Disconnecting
    !foreground && !sessionHeld -> SessionPhase.Idle
    !sessionHeld || !connected -> SessionPhase.Connecting
    link == EngineLink.Down -> SessionPhase.LinkLost
    else -> SessionPhase.Connected
}
