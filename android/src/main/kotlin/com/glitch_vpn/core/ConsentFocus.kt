package com.glitch_vpn.core

internal fun consentTimingMessage(elapsedMs: Long, resultCode: Int): String =
    "consent elapsedMs=$elapsedMs resultCode=$resultCode"
