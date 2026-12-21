package com.glitch_vpn.core

import java.io.Closeable
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertNotEquals
import kotlin.test.assertSame
import kotlin.test.assertTrue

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
    fun blacklistExcludesTheOwnPackageAndTheInstalledAppsListed() {
        assertEquals(
            AppRouting(onlyListed = false, mapOf(own to 10_001, "a" to 10_002)),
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
    fun aWhitelistNeverIncludesPackagesSharingTheVpnUid() {
        val shared = installed + ("alias" to installed.getValue(own))
        assertEquals(routingOf("whitelist", "a"), routingOf("whitelist", "alias", "a", uids = shared))
        assertEquals(everyAppButThisOne, routingOf("whitelist", "alias", uids = shared))
    }

    @Test
    fun anInitiallyEmptyWhitelistActuallyAddsTheVpnExclusionBeforeOpening() {
        val shared = installed + ("alias" to installed.getValue(own))
        for (app in listOf("absent", "alias")) {
            val wanted = routingOf("whitelist", app, uids = shared)
            val applied = mutableListOf<Pair<String, Boolean>>()
            val descriptor = Closeable {}
            assertSame(
                descriptor,
                wanted.establish(
                    currentRouting = { wanted },
                    addRule = { pkg, allowed -> applied.add(pkg to allowed) },
                    open = {
                        assertEquals(listOf(own to false), applied)
                        descriptor
                    },
                ),
            )
        }
    }

    @Test
    fun aRefusedAppRulePreventsEstablishmentInBothModes() {
        for (mode in listOf("whitelist", "blacklist")) {
            val wanted = routingOf(mode, "a", "b")
            val refusal = UnsupportedOperationException()
            var opened = false
            val failure = assertFailsWith<UnsupportedOperationException> {
                wanted.establish(
                    currentRouting = { wanted },
                    addRule = { app, _ -> if (app == "b") throw refusal },
                    open = { opened = true; Closeable {} },
                )
            }
            assertSame(refusal, failure)
            assertFalse(opened)
        }
    }

    @Test
    fun aVanishedWhitelistPackagePreventsEstablishmentEvenWhenTheBuilderAcceptsIt() {
        val wanted = routingOf("whitelist", "a")
        var opened = false
        assertFailsWith<IllegalStateException> {
            wanted.establish(
                currentRouting = { routingOf("whitelist", "a", uids = installed - "a") },
                addRule = { _, _ -> },
                open = { opened = true; Closeable {} },
            )
        }
        assertFalse(opened)
    }

    @Test
    fun aUidChangedByEstablishmentClosesTheUnverifiedDescriptor() {
        val wanted = routingOf("blacklist", "a")
        var current = wanted
        var closed = false
        assertFailsWith<IllegalStateException> {
            wanted.establish(
                currentRouting = { current },
                addRule = { _, _ -> },
                open = {
                    current = routingOf("blacklist", "a", uids = installed + ("a" to 10_007))
                    Closeable { closed = true }
                },
            )
        }
        assertTrue(closed)
    }

    @Test
    fun anAppInstalledAgainIsADifference() {
        val again = installed + ("a" to 10_009)
        assertNotEquals(routingOf("blacklist", "a"), routingOf("blacklist", "a", uids = again))
        assertNotEquals(routingOf("whitelist", "a"), routingOf("whitelist", "a", uids = again))
        assertNotEquals(routingOf("blacklist", "a"), routingOf("blacklist", "a", uids = installed - "a"))
    }
}
