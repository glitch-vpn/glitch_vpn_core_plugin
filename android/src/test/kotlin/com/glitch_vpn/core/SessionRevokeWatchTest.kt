package com.glitch_vpn.core

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

internal class SessionRevokeWatchTest {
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
    fun theNextSessionRevokedDuringThePreviousWatchIsReported() {
        val clock = Clock()
        val sessions = SessionGeneration()
        val slot = SessionRevokeWatch()
        val sources = mutableListOf<Pair<Long, String>>()

        val sessionA = sessions.begin()
        watch(slot, clock, sessionA, { false }, sources)
        clock.advance(500)

        val ended = sessions.current
        sessions.end()
        slot.cancelUnless(ended)

        val sessionB = sessions.begin()
        slot.cancelUnless(sessionB)
        clock.advance(DisconnectSource.WAIT_MS)
        assertEquals(emptyList(), sources)

        assertNotNull(watch(slot, clock, sessionB, { true }, sources))
        clock.advance(DisconnectSource.WAIT_MS)
        assertEquals(listOf(sessionB to DisconnectSource.TAKEN_OVER), sources)
    }

    @Test
    fun aRevokeOfAnotherSessionReplacesTheStaleWatch() {
        val clock = Clock()
        val slot = SessionRevokeWatch()
        val sources = mutableListOf<Pair<Long, String>>()

        watch(slot, clock, 1L, { false }, sources)
        assertNotNull(watch(slot, clock, 2L, { true }, sources))
        clock.advance(DisconnectSource.WAIT_MS)
        assertEquals(listOf(2L to DisconnectSource.TAKEN_OVER), sources)
    }

    @Test
    fun aReplacedWatchSettlingDoesNotDropTheNewWatch() {
        val clock = Clock()
        val slot = SessionRevokeWatch()
        val sources = mutableListOf<String>()
        val watchA = slot.start(1L) {
            RevokeWatch(
                schedule = clock.schedule,
                vpnIsDefault = { false },
                onSource = { sources += it },
            )
        }
        assertNotNull(watchA)
        watchA!!.start()
        val watchB = slot.start(2L) {
            RevokeWatch(
                schedule = clock.schedule,
                vpnIsDefault = { true },
                onSource = { sources += it },
            )
        }
        assertNotNull(watchB)
        slot.finished(watchA)
        assertNull(slot.start(2L) {
            RevokeWatch(
                schedule = clock.schedule,
                vpnIsDefault = { true },
                onSource = { sources += "extra:$it" },
            )
        })
        watchB!!.start()
        clock.advance(DisconnectSource.WAIT_MS)
        assertEquals(listOf(DisconnectSource.TAKEN_OVER), sources)
    }

    @Test
    fun finalizingASessionCancelsAWatchThatIsNotItsOwn() {
        val clock = Clock()
        val slot = SessionRevokeWatch()
        val sources = mutableListOf<Pair<Long, String>>()
        watch(slot, clock, 1L, { false }, sources)
        slot.cancelUnless(2L)
        clock.advance(DisconnectSource.WAIT_MS)
        assertEquals(emptyList(), sources)
    }

    @Test
    fun finalizingASessionKeepsItsOwnWatch() {
        val clock = Clock()
        val slot = SessionRevokeWatch()
        val sources = mutableListOf<Pair<Long, String>>()
        watch(slot, clock, 1L, { false }, sources)
        slot.cancelUnless(1L)
        clock.advance(DisconnectSource.WAIT_MS)
        assertEquals(listOf(1L to DisconnectSource.REVOKED), sources)
    }

    @Test
    fun aSecondRevokeOfTheSameSessionKeepsTheWatch() {
        val clock = Clock()
        val slot = SessionRevokeWatch()
        val sources = mutableListOf<String>()
        val first = slot.start(1L) {
            RevokeWatch(
                schedule = clock.schedule,
                vpnIsDefault = { false },
                onSource = { sources += it },
            )
        }
        assertNotNull(first)
        first!!.start()
        assertNull(slot.start(1L) {
            RevokeWatch(
                schedule = clock.schedule,
                vpnIsDefault = { true },
                onSource = { sources += "replaced:$it" },
            )
        })
        clock.advance(DisconnectSource.WAIT_MS)
        assertEquals(listOf(DisconnectSource.REVOKED), sources)
    }

    @Test
    fun stopCancelsTheSessionsOwnWatch() {
        val clock = Clock()
        val slot = SessionRevokeWatch()
        val sources = mutableListOf<Pair<Long, String>>()
        watch(slot, clock, 1L, { true }, sources)
        slot.cancelUnless(1L)
        slot.stop()
        clock.advance(DisconnectSource.WAIT_MS)
        assertTrue(sources.isEmpty())
    }

    private fun watch(
        slot: SessionRevokeWatch,
        clock: Clock,
        session: Long,
        vpnIsDefault: () -> Boolean,
        sources: MutableList<Pair<Long, String>>,
    ): RevokeWatch? {
        var created: RevokeWatch? = null
        val started = slot.start(session) {
            RevokeWatch(
                schedule = clock.schedule,
                vpnIsDefault = vpnIsDefault,
                onSource = { source ->
                    created?.let { slot.finished(it) }
                    sources += session to source
                },
            ).also { created = it }
        }
        started?.start()
        return started
    }
}
