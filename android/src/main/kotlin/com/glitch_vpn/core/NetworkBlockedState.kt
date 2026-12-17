package com.glitch_vpn.core

internal class NetworkBlockedState<N : Any>(private val emit: (Boolean) -> Unit) {
    private var current: N? = null
    private var blocked: Boolean? = null

    fun available(network: N) {
        current = network
    }

    fun blockedStatusChanged(network: N, blocked: Boolean) {
        if (network == current) update(blocked)
    }

    fun lost(network: N) {
        if (network != current) return
        current = null
        update(false)
    }

    private fun update(blocked: Boolean) {
        if (blocked == this.blocked) return
        this.blocked = blocked
        emit(blocked)
    }
}
