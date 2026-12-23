package com.glitch_vpn.core

import java.util.concurrent.ConcurrentLinkedQueue
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue

internal class CoreCallThreadTest {
    @Test
    fun callAskedForWhileOneIsBlockedIsSkippedNotQueued() {
        val coreCalls = CoreCallThread()
        val release = CountDownLatch(1)
        val firstDone = CountDownLatch(1)
        var calls = 0
        assertTrue(coreCalls.callIfIdle({ calls++; release.await(); "first" }) { firstDone.countDown() })

        assertFalse(coreCalls.callIfIdle({ calls++; "second" }) { })

        release.countDown()
        assertTrue(firstDone.await(5, TimeUnit.SECONDS))
        assertEquals(1, calls)
    }

    @Test
    fun nextCallRunsOnceThePreviousOneReturned() {
        val coreCalls = CoreCallThread()
        repeat(3) { round ->
            val done = CountDownLatch(1)
            var result: String? = null
            assertTrue(coreCalls.callIfIdle({ "round $round" }) { result = it; done.countDown() })
            assertTrue(done.await(5, TimeUnit.SECONDS))
            assertEquals("round $round", result)
        }
    }

    @Test
    fun callThatThrowsHandsOverNullAndFreesTheThread() {
        val coreCalls = CoreCallThread()
        val failed = CountDownLatch(1)
        var result: String? = "unset"
        coreCalls.callIfIdle<String>({ throw UnsatisfiedLinkError("no core") }) { result = it; failed.countDown() }
        assertTrue(failed.await(5, TimeUnit.SECONDS))
        assertNull(result)

        val next = CountDownLatch(1)
        assertTrue(coreCalls.callIfIdle({ "ok" }) { next.countDown() })
        assertTrue(next.await(5, TimeUnit.SECONDS))
    }

    @Test
    fun callInTurnWaitsForTheOneThatRunsAndIsNotSkipped() {
        val coreCalls = CoreCallThread()
        val release = CountDownLatch(1)
        val ran = ConcurrentLinkedQueue<String>()
        val uncaught = ConcurrentLinkedQueue<Throwable>()
        coreCalls.callInTurn { Thread.currentThread().setUncaughtExceptionHandler { _, e -> uncaught += e } }
        coreCalls.callIfIdle({ release.await(); ran += "first" }) { }
        coreCalls.callInTurn { ran += "second" }
        coreCalls.callInTurn { throw UnsatisfiedLinkError("no such call") }
        val last = CountDownLatch(1)
        coreCalls.callInTurn { ran += "last"; last.countDown() }
        assertEquals(emptyList(), ran.toList())

        release.countDown()
        assertTrue(last.await(5, TimeUnit.SECONDS))
        assertEquals(listOf("first", "second", "last"), ran.toList())
        // On Android an uncaught exception ends the process.
        assertEquals(emptyList(), uncaught.toList())
    }
}
