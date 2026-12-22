package com.glitch_vpn.core

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

internal class CoreListenerTest {
    private class Engine(val port: Long, var claim: Int)

    private val sent = mutableListOf<Long>()
    private val listener = CoreListener<Engine>({ it.claim }) { sent += it }

    private val shown = Engine(1, coreClaim(shownAt = 1, systemStart = false))
    private val shownNext = Engine(2, coreClaim(shownAt = 2, systemStart = false))
    private val start = Engine(3, coreClaim(shownAt = 0, systemStart = true))
    private val cancelled = Engine(4, coreClaim(shownAt = 0, systemStart = false))
    private val disconnect = Engine(5, coreClaim(shownAt = 0, systemStart = false))

    private fun offer(vararg engines: Engine) = engines.forEach { listener.offer(it, it.port) }

    private fun allGone() = listOf(shown, shownNext, start, cancelled, disconnect).forEach(listener::gone)

    // Rows 1, 2, 3 and 19.
    @Test
    fun anEngineAloneHearsUntilItIsGone() {
        for (engine in listOf(shown, start, disconnect)) {
            offer(engine)
            assertTrue(listener.hears(engine))
            listener.gone(engine)
            assertEquals(listOf(engine.port, 0L), sent)
            sent.clear()
        }
    }

    @Test
    fun aCoreWithoutTheCallKeepsWhatItHasAndIsAskedAgain() {
        var knows = false
        val listener = CoreListener<Engine>({ it.claim }) {
            if (!knows) throw UnsatisfiedLinkError("nativeSendEventsTo")
            sent += it
        }
        listener.offer(shown, shown.port)
        listener.gone(start)
        assertFalse(listener.hears(shown))
        knows = true
        listener.choose()
        assertTrue(listener.hears(shown))
        assertEquals(listOf(shown.port), sent)
    }

    // Rows 4, 5 and 7.
    @Test
    fun theInterfaceTakesTheEventsWithItsOffer() {
        for (handler in listOf(start, disconnect)) {
            offer(handler)
            listener.choose()
            assertEquals(listOf(handler.port), sent)
            offer(shown)
            assertEquals(listOf(handler.port, shown.port), sent)
            allGone()
            sent.clear()
        }
    }

    // Rows 6, 7 and 18.
    @Test
    fun aHandlerThatComesAndGoesUnderTheInterfaceMovesNothing() {
        offer(shown, start, disconnect)
        listener.gone(start)
        listener.gone(disconnect)
        assertEquals(listOf(shown.port), sent)
    }

    // Rows 9 and 17.
    @Test
    fun ofTwoHandlersTheLastToOfferHears() {
        for ((first, last) in listOf(cancelled to disconnect, disconnect to cancelled)) {
            offer(first, last)
            listener.gone(last)
            assertEquals(listOf(first.port, last.port, first.port), sent)
            allGone()
            sent.clear()
        }
    }

    // Row 10.
    @Test
    fun aStartHearsBeforeACancelledOneInEitherOrder() {
        for (order in listOf(listOf(start, cancelled), listOf(cancelled, start))) {
            offer(*order.toTypedArray())
            assertEquals(start.port, sent.last())
            allGone()
            sent.clear()
        }
    }

    // Row 9, with the start cancelled after the disconnect's handler has offered.
    @Test
    fun aCancelledStartGivesTheEventsToTheHandlerThatCameLater() {
        offer(start, disconnect)
        start.claim = HANDLER_CLAIM
        listener.choose()
        assertEquals(listOf(start.port, disconnect.port), sent)
    }

    // Rows 11, 12 and 16.
    @Test
    fun theInterfaceShownLastHearsOnceItHasAPortAndItsPredecessorsEndMovesNothing() {
        offer(shown, start)
        listener.choose()
        offer(shownNext)
        listener.gone(shown)
        assertEquals(listOf(shown.port, shownNext.port), sent)

        allGone()
        sent.clear()
        offer(shownNext, shown)
        assertEquals(listOf(shownNext.port), sent)
    }

    // Row 13.
    @Test
    fun anEngineThatIsShownAfterItsOfferHears() {
        val warmed = Engine(6, HANDLER_CLAIM)
        offer(warmed, start)
        warmed.claim = coreClaim(shownAt = 3, systemStart = false)
        listener.choose()
        assertEquals(listOf(warmed.port, start.port, warmed.port), sent)
    }

    // Row 15.
    @Test
    fun theStartHearsAgainAsSoonAsTheInterfaceIsGone() {
        offer(start, shown, cancelled)
        listener.gone(shown)
        assertEquals(listOf(start.port, shown.port, start.port), sent)
    }

    // Row 22.
    @Test
    fun aRestartedIsolatesNewPortReplacesTheOld() {
        offer(shown, start)
        listener.offer(shown, 7)
        assertEquals(listOf(shown.port, 7L), sent)
    }

    // Rows 23 and 24.
    @Test
    fun onlyTheListenersOwnOfferIsSentAgain() {
        offer(shown, start)
        offer(start)
        assertEquals(listOf(shown.port), sent)
        offer(shown)
        assertEquals(listOf(shown.port, shown.port), sent)
    }
}
