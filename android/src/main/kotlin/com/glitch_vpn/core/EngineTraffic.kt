package com.glitch_vpn.core

internal enum class EngineLink { Up, Down }

internal data class EngineTraffic(val rx: Long, val tx: Long, val link: EngineLink?)

/**
 * The core's `glitchEngineTraffic` answer: "rx,tx,link" with the byte counts and
 * the engine's link state, `up` or `down`, empty while the core does not know it.
 * An older core answers "rx,tx". The empty answer while no engine runs,
 * `starting` while one starts, and anything malformed, is null.
 */
internal fun parseEngineTraffic(raw: String): EngineTraffic? {
    val parts = raw.split(",")
    if (parts.size !in 2..3) return null
    val rx = parts[0].trim().toLongOrNull() ?: return null
    val tx = parts[1].trim().toLongOrNull() ?: return null
    val link = when (parts.getOrNull(2)) {
        "up" -> EngineLink.Up
        "down" -> EngineLink.Down
        null, "" -> null
        else -> return null
    }
    return EngineTraffic(rx, tx, link)
}
