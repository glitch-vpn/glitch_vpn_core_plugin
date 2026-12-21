package com.glitch_vpn.core

import java.io.Closeable
import java.io.IOException
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertSame
import kotlin.test.assertTrue

internal class ServiceSessionTest {
    @Test
    fun theTunnelStillReturnsAValidFdAndTheProxyReturnsNone() {
        assertTrue(SessionKind.Tunnel.startIsReady(42))
        assertFalse(SessionKind.Tunnel.startIsReady(null))
        assertFalse(SessionKind.Tunnel.startIsReady(-1))
        assertFalse(SessionKind.Tunnel.startIsReady(0))
        assertTrue(SessionKind.Proxy.startIsReady(null))
        assertFalse(SessionKind.Proxy.startIsReady(42))
    }

    @Test
    fun eachConfirmedSwitchCanResetNotificationTrafficOnlyOnce() {
        val session = ServiceSession<Interface>()
        session.hold(SessionKind.Tunnel)
        assertFalse(session.confirmNotificationSwitch(null))
        assertTrue(session.confirmNotificationSwitch(6))
        assertFalse(session.confirmNotificationSwitch(6))
        assertFalse(session.confirmNotificationSwitch(5))
        assertEquals(6L, session.notificationSwapRevision)
        assertTrue(session.confirmNotificationSwitch(7))
        session.hold(SessionKind.Tunnel)
        assertEquals(0L, session.notificationSwapRevision)
    }

    @Test
    fun bothKindsHoldTheForegroundSessionUntilReleased() {
        val session = ServiceSession<Interface>()
        assertFalse(session.held)
        for (kind in SessionKind.entries) {
            session.hold(kind)
            assertTrue(session.held)
            assertEquals(kind, session.kind)
            session.release()
            assertFalse(session.held)
            assertNull(session.kind)
        }
    }

    private class Interface : Closeable {
        var closes = 0
        override fun close() { closes += 1 }
    }

    @Test
    fun aTunnelKeepsItsInterfaceUntilTheNextOneStands() {
        val session = ServiceSession<Interface>()
        val first = Interface()
        val second = Interface()
        session.hold(SessionKind.Tunnel, first)
        session.beginReplace()
        assertTrue(session.replacing)
        assertFalse(session.engineStarted())
        assertEquals(0, first.closes)

        session.hold(SessionKind.Tunnel, second)
        assertFalse(session.replacing)
        assertEquals(1, first.closes)
        assertEquals(0, second.closes)
        session.release()
        assertEquals(1, first.closes)
        assertEquals(1, second.closes)
    }

    private val built = TunnelInterface(
        addresses = listOf("10.0.0.2/32", "fdfe::2/128"),
        routes = listOf("0.0.0.0/0", "::/0"),
        dnsServers = listOf("1.1.1.1"),
        mtu = 1420,
        apps = AppRouting(onlyListed = false, mapOf("app.example.own" to 10_001)),
    )

    @Test
    fun replacementEstablishesTheNewInterfaceBeforeClosingTheOldOne() {
        val session = ServiceSession<Interface>()
        val tunnel = Interface()
        val next = Interface()
        val changed = built.copy(mtu = 1280)
        session.hold(SessionKind.Tunnel, tunnel, built)
        session.beginReplace()

        val opened = session.prepareTunnel(changed, engineEnded = true) {
            assertEquals(0, tunnel.closes)
            next
        }
        assertSame(next, opened)
        assertEquals(0, tunnel.closes)
        session.hold(SessionKind.Tunnel, opened, changed)
        assertEquals(1, tunnel.closes)
        assertEquals(0, next.closes)
        assertTrue(session.standsFor(changed))
    }

    @Test
    fun replacementReusesAnUnchangedInterfaceAfterItsReaderEnds() {
        val session = ServiceSession<Interface>()
        val tunnel = Interface()
        session.hold(SessionKind.Tunnel, tunnel, built)
        session.beginReplace()

        val failure = assertFailsWith<IllegalStateException> {
            session.prepareTunnel(built, engineEnded = false) { error("opened an interface") }
        }
        assertEquals("The previous engine has not released the TUN", failure.message)
        val opened = session.prepareTunnel(built, engineEnded = true) { error("opened an interface") }
        assertSame(tunnel, opened)
        session.hold(SessionKind.Tunnel, opened, built)
        assertEquals(0, tunnel.closes)
    }

    @Test
    fun aFullReplaceCannotArmOrConfirmAStandingTunnelGuard() {
        val session = ServiceSession<Interface>()
        session.hold(SessionKind.Tunnel, Interface(), built)
        val guards = SessionGuards()
        assertTrue(guards.arm("before-replace", 1) { session.standsFor(built) })

        session.beginReplace()

        assertFalse(guards.arm("during-replace", 1) { session.standsFor(built) })
        assertFalse(guards.confirm("before-replace"))
    }

    @Test
    fun aChangeUnderTheStandingTunnelNeedsTheSameBuildIncludingAnAppsUid() {
        val session = ServiceSession<Interface>()
        val tunnel = Interface()
        session.hold(SessionKind.Tunnel, tunnel, built)
        assertTrue(session.standsFor(built.copy()))
        assertFalse(
            session.standsFor(
                built.copy(apps = built.apps.copy(uids = mapOf("app.example.own" to 10_099))),
            ),
        )
        session.release()
        assertFalse(session.standsFor(built))
    }

    @Test
    fun replacementRefusesChangedUidsForTheSamePackages() {
        val session = ServiceSession<Interface>()
        val withRule = built.copy(apps = built.apps.copy(uids = built.apps.uids + ("a" to 10_002)))
        val reassigned = withRule.copy(apps = withRule.apps.copy(uids = withRule.apps.uids + ("a" to 10_099)))
        session.hold(SessionKind.Tunnel, Interface(), withRule)
        assertTrue(session.hasReassignedAppUids(reassigned))
        assertFalse(session.hasReassignedAppUids(withRule))
        assertFalse(session.hasReassignedAppUids(built))
        session.beginReplace()
        val failure = assertFailsWith<IllegalStateException> {
            session.prepareTunnel(reassigned, engineEnded = true) { error("opened an interface") }
        }
        assertEquals("App UIDs changed while the VPN interface was held", failure.message)
        session.release()
        assertFalse(session.hasReassignedAppUids(reassigned))
    }

    @Test
    fun anyDifferenceInWhatItIsBuiltFromNeedsAnotherInterface() {
        val session = ServiceSession<Interface>()
        session.hold(SessionKind.Tunnel, Interface(), built)
        for (other in listOf(
            built.copy(addresses = listOf("10.0.0.2/32")),
            built.copy(routes = listOf("0.0.0.0/0")),
            built.copy(dnsServers = listOf("9.9.9.9")),
            built.copy(mtu = 1280),
            built.copy(apps = built.apps.copy(onlyListed = true)),
            built.copy(apps = built.apps.copy(uids = built.apps.uids + ("a" to 10_002))),
        )) {
            assertFalse(session.standsFor(other))
        }
    }

    @Test
    fun aRevokedInterfaceCannotBeReused() {
        val session = ServiceSession<Interface>()
        session.hold(SessionKind.Tunnel, Interface(), built)
        session.interfaceRevoked()
        assertFalse(session.standsFor(built))
    }

    @Test
    fun aGuardChecksTheOriginalSessionAndAppUidAgainWhenTheCoreNeedsIt() {
        val session = ServiceSession<Interface>()
        session.hold(SessionKind.Tunnel, Interface(), built)
        val guards = SessionGuards()
        val generation = SessionGeneration()
        val original = generation.current
        var effective = built
        val matches = { session.standsFor(effective) && generation.isCurrent(original) }
        assertTrue(guards.arm("before-uid-change", original, matches))
        assertTrue(guards.arm("before-session-change", original, matches))
        assertTrue(guards.confirm("before-uid-change"))
        effective = built.copy(apps = built.apps.copy(uids = mapOf("app.example.own" to 10_099)))
        assertFalse(guards.confirm("before-uid-change"))
        effective = built
        generation.begin()
        assertFalse(guards.confirm("before-session-change"))
    }

    @Test
    fun aGuardFailsClosedWhenMissingStoppedRetiredOrUnavailable() {
        val guards = SessionGuards()
        assertFalse(guards.confirm("absent"))
        var stopped = false
        assertTrue(guards.arm("stopped", 1) {
            if (stopped) guards.clear()
            true
        })
        stopped = true
        assertFalse(guards.confirm("stopped"))

        assertTrue(guards.arm("older", 1) { true })
        assertTrue(guards.arm("newer", 1) { true })
        assertTrue(guards.confirm("older"))
        guards.drop("older")
        assertFalse(guards.confirm("older"))
        assertTrue(guards.confirm("newer"))

        var unavailable = false
        assertTrue(guards.arm("unavailable", 1) {
            check(!unavailable)
            true
        })
        unavailable = true
        assertFalse(guards.confirm("unavailable"))
    }

    @Test
    fun aTerminalGuardClosesItsInterfaceWithoutCheckingAppsAgain() {
        val guards = SessionGuards()
        val generations = SessionGeneration()
        val session = ServiceSession<Interface>()
        val tunnel = Interface()
        session.hold(SessionKind.Tunnel, tunnel)
        var checks = 0
        assertTrue(guards.arm("swap", generations.current) { ++checks == 1 })
        val pending = mutableListOf<() -> Unit>()
        guards.finish("swap", generations, { pending.add(it) }, session::release)
        guards.finish("swap", generations, { pending.add(it) }, session::release)
        assertEquals(1, checks)
        assertEquals(1, pending.size)
        assertEquals(0, tunnel.closes)
        pending.single().invoke()
        assertEquals(1, tunnel.closes)
        assertFalse(guards.confirm("swap"))
    }

    @Test
    fun aQueuedTerminalGuardCannotCloseAReplacementInterface() {
        val guards = SessionGuards()
        val generations = SessionGeneration()
        val session = ServiceSession<Interface>()
        session.hold(SessionKind.Tunnel, Interface())
        assertTrue(guards.arm("swap", generations.current) { true })
        val pending = mutableListOf<() -> Unit>()
        guards.finish("swap", generations, { pending.add(it) }, session::release)
        generations.end()
        generations.begin()
        val next = Interface()
        session.hold(SessionKind.Tunnel, next)
        pending.single().invoke()
        assertEquals(0, next.closes)
        assertTrue(session.hasInterface)
    }

    @Test
    fun aProxyLetsTheTunnelsInterfaceGoOnceItsEngineHasStarted() {
        val session = ServiceSession<Interface>()
        val tunnel = Interface()
        session.hold(SessionKind.Tunnel, tunnel)
        session.beginReplace()
        session.hold(SessionKind.Proxy)
        assertTrue(session.hasInterface)
        assertEquals(0, tunnel.closes)

        assertTrue(session.engineStarted())
        assertFalse(session.hasInterface)
        assertEquals(1, tunnel.closes)
        assertFalse(session.engineStarted())
    }

    @Test
    fun aProxyThatDoesNotStartLetsTheTunnelsInterfaceGoAtItsEnd() {
        val session = ServiceSession<Interface>()
        val tunnel = Interface()
        session.hold(SessionKind.Tunnel, tunnel)
        session.hold(SessionKind.Proxy)
        session.hold(SessionKind.Proxy)
        assertEquals(0, tunnel.closes)
        session.release()
        assertEquals(1, tunnel.closes)
    }

    @Test
    fun aTunnelTakesOverTheInterfaceAProxyStillHeld() {
        val session = ServiceSession<Interface>()
        val first = Interface()
        val second = Interface()
        session.hold(SessionKind.Tunnel, first)
        session.hold(SessionKind.Proxy)
        session.hold(SessionKind.Tunnel, second)
        assertEquals(1, first.closes)
        assertFalse(session.engineStarted())
        assertEquals(0, second.closes)
    }

    @Test
    fun aReplaceThatEndsWithNoNewSessionLetsTheInterfaceGo() {
        val session = ServiceSession<Interface>()
        val tunnel = Interface()
        session.hold(SessionKind.Tunnel, tunnel)
        session.beginReplace()
        session.release()
        assertEquals(1, tunnel.closes)
        assertFalse(session.held)
        assertFalse(session.replacing)
    }

    @Test
    fun aCloseThatFailsIsToldAndNotTriedAgain() {
        val failures = mutableListOf<Throwable>()
        val session = ServiceSession<Closeable> { failures += it }
        session.hold(SessionKind.Tunnel, Closeable { throw IOException("x") })
        session.release()
        session.release()
        assertEquals(1, failures.size)
        assertFalse(session.held)
    }

    @Test
    fun revokeStillAppliesToTheTunnelAfterReplacingAProxy() {
        val session = ServiceSession<Interface>()
        session.hold(SessionKind.Tunnel)
        assertTrue(session.shouldHandleRevoke())
        session.hold(SessionKind.Proxy)
        assertFalse(session.shouldHandleRevoke())
        session.hold(SessionKind.Tunnel)
        assertTrue(session.shouldHandleRevoke())
    }

    @Test
    fun anEmptyTrafficReadCanReleaseAnEndedOrAbandonedProxy() {
        val session = ServiceSession<Interface>()
        session.hold(SessionKind.Tunnel)
        assertFalse(session.shouldFinalizeProxy("", true, false, 61_000))
        assertFalse(session.shouldFinalizeProxy("", false, false, 61_000))
        session.hold(SessionKind.Proxy)
        assertFalse(session.shouldFinalizeProxy("", false, true, 61_000))
        assertFalse(session.shouldFinalizeProxy("", false, false, 59_999))
        assertFalse(session.shouldFinalizeProxy(null, true, false, 61_000))
        assertFalse(session.shouldFinalizeProxy("0,0", true, false, 61_000))
        assertTrue(session.shouldFinalizeProxy("", true, false, 0))
        assertTrue(session.shouldFinalizeProxy("", false, false, 60_000))
    }

    @Test
    fun theTunnelStillFollowsTheNetworkBeneathItOnEachAndroidVersion() {
        val before = mapOf(
            23 to NetworkFollowRegistration.Unavailable,
            24 to NetworkFollowRegistration.Default,
            25 to NetworkFollowRegistration.Default,
            26 to NetworkFollowRegistration.DefaultOnHandler,
            27 to NetworkFollowRegistration.DefaultOnHandler,
            28 to NetworkFollowRegistration.RequestNonVpn,
            30 to NetworkFollowRegistration.RequestNonVpn,
            31 to NetworkFollowRegistration.BestNonVpn,
            36 to NetworkFollowRegistration.BestNonVpn,
        )
        for ((sdk, registration) in before) {
            assertEquals(registration, networkFollowRegistration(SessionKind.Tunnel, sdk), "SDK $sdk")
        }
    }

    @Test
    fun aProxyFollowsTheAppsDefaultNetworkIncludingAnotherVpn() {
        assertEquals(NetworkFollowRegistration.Unavailable, networkFollowRegistration(SessionKind.Proxy, 23))
        assertEquals(NetworkFollowRegistration.Default, networkFollowRegistration(SessionKind.Proxy, 24))
        for (sdk in listOf(26, 28, 31, 36)) {
            assertEquals(NetworkFollowRegistration.DefaultOnHandler, networkFollowRegistration(SessionKind.Proxy, sdk))
        }
    }
}
