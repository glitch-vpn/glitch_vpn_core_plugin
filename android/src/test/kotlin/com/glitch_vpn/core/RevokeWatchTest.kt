package com.glitch_vpn.core

import android.net.NetworkCapabilities
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

internal class RevokeWatchTest {
    private class Clock {
        private class Task(val due: Long, val action: () -> Unit, var cancelled: Boolean)

        private val tasks = mutableListOf<Task>()
        var now = 0L

        val schedule: (Long, () -> Unit) -> () -> Unit = { delayMs, action ->
            val task = Task(now + delayMs, action, false)
            tasks += task
            val cancel: () -> Unit = { task.cancelled = true }
            cancel
        }

        fun advance(ms: Long) {
            val target = now + ms
            while (true) {
                val next = tasks
                    .filter { !it.cancelled && it.due <= target }
                    .minByOrNull { it.due }
                    ?: break
                tasks.remove(next)
                now = next.due
                next.action()
            }
            now = target
        }
    }

    @Test
    fun theWaitIsTwoSeconds() {
        assertEquals(2_000L, DisconnectSource.WAIT_MS)
        assertEquals("takenOver", DisconnectSource.TAKEN_OVER)
        assertEquals("revoked", DisconnectSource.REVOKED)
        assertEquals("notification", DisconnectSource.NOTIFICATION)
    }

    @Test
    fun aVpnTransportIsTheTakeoverSignal() {
        assertTrue(networkIsVpn { it == NetworkCapabilities.TRANSPORT_VPN })
        assertFalse(networkIsVpn { false })
        assertFalse(networkIsVpn { it == NetworkCapabilities.TRANSPORT_WIFI })
    }

    @Test
    fun aVpnThatStaysTheDefaultForTheWaitIsTakenOver() {
        val clock = Clock()
        val sources = mutableListOf<String>()
        watch(clock, { true }, sources).start()
        clock.advance(DisconnectSource.WAIT_MS - 1)
        assertTrue(sources.isEmpty())
        clock.advance(1)
        assertEquals(listOf(DisconnectSource.TAKEN_OVER), sources)
        clock.advance(5_000)
        assertEquals(1, sources.size)
    }

    @Test
    fun noVpnWithinTheWaitIsRevoked() {
        val clock = Clock()
        val sources = mutableListOf<String>()
        watch(clock, { false }, sources).start()
        clock.advance(DisconnectSource.WAIT_MS - 1)
        assertTrue(sources.isEmpty())
        clock.advance(1)
        assertEquals(listOf(DisconnectSource.REVOKED), sources)
    }

    @Test
    fun aVpnThatAppearsAfterAClearLookIsTakenOver() {
        val clock = Clock()
        var vpn = false
        val sources = mutableListOf<String>()
        watch(clock, { vpn }, sources).start()
        clock.advance(DisconnectSource.POLL_MS - 1)
        assertTrue(sources.isEmpty())
        vpn = true
        clock.advance(1)
        assertEquals(listOf(DisconnectSource.TAKEN_OVER), sources)
        clock.advance(DisconnectSource.WAIT_MS)
        assertEquals(1, sources.size)
    }

    @Test
    fun aVpnThatDropsDuringTheWaitIsRevoked() {
        val clock = Clock()
        var vpn = true
        val sources = mutableListOf<String>()
        watch(clock, { vpn }, sources).start()
        clock.advance(DisconnectSource.POLL_MS - 1)
        vpn = false
        clock.advance(1)
        assertTrue(sources.isEmpty())
        clock.advance(DisconnectSource.WAIT_MS)
        assertEquals(listOf(DisconnectSource.REVOKED), sources)
    }

    @Test
    fun aThrowingCheckIsNotAVpn() {
        val clock = Clock()
        var calls = 0
        val sources = mutableListOf<String>()
        watch(clock, {
            calls += 1
            if (calls == 1) throw SecurityException("unavailable")
            false
        }, sources).start()
        clock.advance(DisconnectSource.WAIT_MS)
        assertEquals(listOf(DisconnectSource.REVOKED), sources)
        assertTrue(calls > 1)
    }

    @Test
    fun stopReportsNothing() {
        val clock = Clock()
        val sources = mutableListOf<String>()
        val watch = watch(clock, { true }, sources)
        watch.start()
        watch.stop()
        clock.advance(DisconnectSource.WAIT_MS + 1_000)
        assertTrue(sources.isEmpty())
    }

    private fun watch(
        clock: Clock,
        vpnIsDefault: () -> Boolean,
        sources: MutableList<String>,
    ) = RevokeWatch(
        schedule = clock.schedule,
        vpnIsDefault = vpnIsDefault,
        onSource = { sources += it },
    )
}
