package com.glitch_vpn.core

/**
 * One headless disconnect at a time.
 *
 * [begin] is false while one is open, so a second request is not dropped
 * once [finished] has run. The service finishes it when the disconnect is
 * done and when it finalizes, not only when the engine's timer fires.
 */
internal class HeadlessDisconnect {
    private var open = false

    fun begin(): Boolean {
        if (open) return false
        open = true
        return true
    }

    fun finished() {
        open = false
    }
}
