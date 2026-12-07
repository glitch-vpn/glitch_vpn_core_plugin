package com.glitch_vpn.core

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

internal class DefaultNetworkFollowTest {
    private class FakeScheduler {
        private class Task(val due: Long, val action: () -> Unit, var cancelled: Boolean)

        private val tasks = mutableListOf<Task>()
        var now = 0L
        val resets = mutableListOf<Long>()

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

        fun follow(debounceMs: Long = 1_000L) = DefaultNetworkFollow<String>(
            debounceMs = debounceMs,
            schedule = schedule,
            reset = { resets += now },
        )
    }

    @Test
    fun firstNetworkSetsUnderlyingAndDoesNotReset() {
        val clock = FakeScheduler()
        val follow = clock.follow()
        assertEquals(UnderlyingNetworks.Set, follow.onDefault("wifi"))
        clock.advance(10_000)
        assertTrue(clock.resets.isEmpty())
    }

    @Test
    fun changesWithinTheSecondCoalesceAndTheLastOneWins() {
        val clock = FakeScheduler()
        val follow = clock.follow()
        assertEquals(UnderlyingNetworks.Set, follow.onDefault("wifi"))
        assertEquals(UnderlyingNetworks.Set, follow.onDefault("cell"))
        clock.advance(400)
        assertEquals(UnderlyingNetworks.Set, follow.onDefault("ethernet"))
        clock.advance(999)
        assertTrue(clock.resets.isEmpty())
        clock.advance(1)
        assertEquals(listOf(1_400L), clock.resets)
    }

    @Test
    fun aChangeAfterTheDebounceResetsAgain() {
        val clock = FakeScheduler()
        val follow = clock.follow()
        follow.onDefault("wifi")
        follow.onDefault("cell")
        clock.advance(1_000)
        assertEquals(listOf(1_000L), clock.resets)
        assertEquals(UnderlyingNetworks.Set, follow.onDefault("ethernet"))
        clock.advance(1_000)
        assertEquals(listOf(1_000L, 2_000L), clock.resets)
    }

    @Test
    fun losingTheNetworkDoesNotResetUntilANewOneArrives() {
        val clock = FakeScheduler()
        val follow = clock.follow()
        follow.onDefault("wifi")
        follow.onDefault("cell")
        clock.advance(400)
        assertEquals(UnderlyingNetworks.Clear, follow.onLost("cell"))
        clock.advance(5_000)
        assertTrue(clock.resets.isEmpty())
        assertEquals(UnderlyingNetworks.Set, follow.onDefault("ethernet"))
        clock.advance(999)
        assertTrue(clock.resets.isEmpty())
        clock.advance(1)
        assertEquals(listOf(6_400L), clock.resets)
    }

    @Test
    fun lossOfThePreviousNetworkKeepsTheResetForTheNewOne() {
        val clock = FakeScheduler()
        val follow = clock.follow()
        follow.onDefault("wifi")
        follow.onDefault("cell")
        assertEquals(UnderlyingNetworks.Keep, follow.onLost("wifi"))
        clock.advance(1_000)
        assertEquals(listOf(1_000L), clock.resets)
    }

    @Test
    fun sameNetworkDoesNotReset() {
        val clock = FakeScheduler()
        val follow = clock.follow()
        assertEquals(UnderlyingNetworks.Set, follow.onDefault("wifi"))
        assertEquals(UnderlyingNetworks.Keep, follow.onDefault("wifi"))
        assertEquals(UnderlyingNetworks.Keep, follow.onDefault("wifi"))
        clock.advance(10_000)
        assertTrue(clock.resets.isEmpty())
    }

    @Test
    fun sameNetworkLeavesAPendingResetInPlace() {
        val clock = FakeScheduler()
        val follow = clock.follow()
        follow.onDefault("wifi")
        follow.onDefault("cell")
        clock.advance(400)
        assertEquals(UnderlyingNetworks.Keep, follow.onDefault("cell"))
        clock.advance(600)
        assertEquals(listOf(1_000L), clock.resets)
    }

    @Test
    fun stopCancelsAPendingReset() {
        val clock = FakeScheduler()
        val follow = clock.follow()
        follow.onDefault("wifi")
        follow.onDefault("cell")
        clock.advance(400)
        follow.stop()
        clock.advance(10_000)
        assertTrue(clock.resets.isEmpty())
        assertEquals(UnderlyingNetworks.Keep, follow.onDefault("ethernet"))
        assertEquals(UnderlyingNetworks.Keep, follow.onLost("cell"))
        clock.advance(10_000)
        assertTrue(clock.resets.isEmpty())
    }

    @Test
    fun aReplacedEngineDropsThePendingResetAndKeepsFollowing() {
        val clock = FakeScheduler()
        val follow = clock.follow()
        follow.onDefault("wifi")
        follow.onDefault("cell")
        clock.advance(400)
        follow.engineReplaced()
        clock.advance(10_000)
        assertTrue(clock.resets.isEmpty())
        assertEquals(UnderlyingNetworks.Keep, follow.onDefault("cell"))
        assertEquals(UnderlyingNetworks.Set, follow.onDefault("wifi"))
        clock.advance(1_000)
        assertEquals(listOf(11_400L), clock.resets)
    }
}
