package com.glitch_vpn.core

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNotEquals

internal class SplitTunnelAppsTest {
    private val own = "app.example.own"
    private val installed = mapOf(own to 10_001, "a" to 10_002, "b" to 10_003)

    private fun routingOf(splitType: String?, vararg apps: String, uids: Map<String, Int> = installed) =
        appRouting(splitType, apps.toList(), own, uids::get)

    private val everyAppButThisOne = AppRouting(onlyListed = false, mapOf(own to 10_001))

    @Test
    fun whitelistNeverAddsTheOwnPackage() {
        assertEquals(AppRouting(onlyListed = true, mapOf("a" to 10_002)), routingOf("whitelist", own, "a"))
    }

    @Test
    fun whitelistWithNoOtherInstalledAppFallsBackToExcludingTheOwnPackage() {
        assertEquals(everyAppButThisOne, routingOf("whitelist"))
        assertEquals(everyAppButThisOne, routingOf("whitelist", own))
        assertEquals(everyAppButThisOne, routingOf("whitelist", "gone", "absent"))
    }

    @Test
    fun whitelistWithSomeInstalledAppsKeepsThemAndSkipsTheAbsent() {
        assertEquals(
            AppRouting(onlyListed = true, mapOf("a" to 10_002, "b" to 10_003)),
            routingOf("WhiteList", "a", "gone", "b"),
        )
    }

    @Test
    fun blacklistExcludesTheOwnPackageAndTheListed() {
        assertEquals(
            AppRouting(onlyListed = false, mapOf(own to 10_001, "a" to 10_002, "gone" to null)),
            routingOf("blacklist", "a", own, "gone"),
        )
    }

    @Test
    fun noSplitTunnelExcludesTheOwnPackage() {
        assertEquals(everyAppButThisOne, routingOf(null))
        assertEquals(everyAppButThisOne, routingOf("blacklist"))
        assertEquals(everyAppButThisOne, routingOf(null, "a"))
    }

    @Test
    fun theOrderOfTheListIsNoDifference() {
        assertEquals(routingOf("blacklist", "a", "b"), routingOf("blacklist", "b", "a", "b"))
    }

    @Test
    fun anAppInstalledAgainIsADifference() {
        val again = installed + ("a" to 10_009)
        assertNotEquals(routingOf("blacklist", "a"), routingOf("blacklist", "a", uids = again))
        assertNotEquals(routingOf("whitelist", "a"), routingOf("whitelist", "a", uids = again))
        assertNotEquals(routingOf("blacklist", "a"), routingOf("blacklist", "a", uids = installed - "a"))
    }
}
