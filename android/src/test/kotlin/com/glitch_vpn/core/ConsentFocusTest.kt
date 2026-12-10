package com.glitch_vpn.core

import android.app.Activity
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

internal class ConsentFocusTest {
    @Test
    fun focusIsLostOnlyWhenTheWindowReportsItLost() {
        val focus = ConsentFocus()
        assertFalse(focus.lostFocus)
        focus.onWindowFocusChanged(true)
        assertFalse(focus.lostFocus)
        focus.onWindowFocusChanged(false)
        assertTrue(focus.lostFocus)
        focus.onWindowFocusChanged(true)
        assertTrue(focus.lostFocus)
    }

    @Test
    fun eachConsentStartsWithFocusHeld() {
        val first = ConsentFocus()
        first.onWindowFocusChanged(false)
        val second = ConsentFocus()
        assertTrue(first.lostFocus)
        assertFalse(second.lostFocus)
    }

    @Test
    fun theTimingLogNamesTheElapsedTimeTheResultAndFocus() {
        assertEquals(
            "consent elapsedMs=1000 resultCode=${Activity.RESULT_CANCELED} lostFocus=false",
            consentTimingMessage(1000, Activity.RESULT_CANCELED, false),
        )
        assertEquals(
            "consent elapsedMs=40 resultCode=${Activity.RESULT_OK} lostFocus=true",
            consentTimingMessage(40, Activity.RESULT_OK, true),
        )
    }

    @Test
    fun focusDoesNotChangeTheThousandMillisecondRule() {
        assertEquals(
            ConsentClose.CLOSED_AT_ONCE,
            ConsentClose.classify(Activity.RESULT_CANCELED, ConsentClose.CLOSED_AT_ONCE_MS),
        )
        assertEquals(
            ConsentClose.REFUSED,
            ConsentClose.classify(Activity.RESULT_CANCELED, ConsentClose.CLOSED_AT_ONCE_MS + 1),
        )
        assertEquals(
            ConsentClose.GRANTED,
            ConsentClose.classify(Activity.RESULT_OK, 0),
        )
    }
}
