package com.glitch_vpn.core

import kotlin.test.Test
import kotlin.test.assertEquals

internal class NetworkBlockedStateTest {
    @Test
    fun reportsChangesOnlyForTheCurrentDefaultNetwork() {
        val reports = mutableListOf<Boolean>()
        val state = NetworkBlockedState<String>(reports::add)
        state.available("wifi")
        state.blockedStatusChanged("wifi", true)
        state.blockedStatusChanged("wifi", true)
        state.available("mobile")
        state.lost("wifi")
        state.blockedStatusChanged("wifi", false)
        state.blockedStatusChanged("mobile", true)
        state.blockedStatusChanged("mobile", false)
        state.lost("mobile")
        assertEquals(listOf(true, false), reports)
    }

    @Test
    fun losingABlockedNetworkClearsTheBlock() {
        val reports = mutableListOf<Boolean>()
        val state = NetworkBlockedState<String>(reports::add)
        state.available("wifi")
        state.blockedStatusChanged("wifi", true)
        state.lost("wifi")
        state.blockedStatusChanged("wifi", true)
        assertEquals(listOf(true, false), reports)
    }
}
