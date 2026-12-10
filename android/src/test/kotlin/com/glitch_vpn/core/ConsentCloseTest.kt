package com.glitch_vpn.core

import android.app.Activity
import kotlin.test.Test
import kotlin.test.assertEquals

internal class ConsentCloseTest {
    @Test
    fun aCancelWithin500MsIsClosedAtOnce() {
        assertEquals(500L, ConsentClose.CLOSED_AT_ONCE_MS)
        assertEquals("closedAtOnce", ConsentClose.CLOSED_AT_ONCE)
        assertEquals(
            ConsentClose.CLOSED_AT_ONCE,
            ConsentClose.classify(Activity.RESULT_CANCELED, 0),
        )
        assertEquals(
            ConsentClose.CLOSED_AT_ONCE,
            ConsentClose.classify(Activity.RESULT_CANCELED, 1),
        )
        assertEquals(
            ConsentClose.CLOSED_AT_ONCE,
            ConsentClose.classify(Activity.RESULT_CANCELED, 99),
        )
        assertEquals(
            ConsentClose.CLOSED_AT_ONCE,
            ConsentClose.classify(Activity.RESULT_CANCELED, ConsentClose.CLOSED_AT_ONCE_MS),
        )
    }

    @Test
    fun aLaterCancelIsTheUsersRefusal() {
        assertEquals("refused", ConsentClose.REFUSED)
        assertEquals(
            ConsentClose.REFUSED,
            ConsentClose.classify(Activity.RESULT_CANCELED, 720),
        )
        assertEquals(
            ConsentClose.REFUSED,
            ConsentClose.classify(Activity.RESULT_CANCELED, ConsentClose.CLOSED_AT_ONCE_MS + 1),
        )
        assertEquals(
            ConsentClose.REFUSED,
            ConsentClose.classify(Activity.RESULT_CANCELED, 5_000),
        )
    }

    @Test
    fun anAcceptanceIsGrantedHoweverFast() {
        assertEquals("granted", ConsentClose.GRANTED)
        assertEquals(ConsentClose.GRANTED, ConsentClose.classify(Activity.RESULT_OK, 0))
        assertEquals(
            ConsentClose.GRANTED,
            ConsentClose.classify(Activity.RESULT_OK, ConsentClose.CLOSED_AT_ONCE_MS),
        )
        assertEquals(ConsentClose.GRANTED, ConsentClose.classify(Activity.RESULT_OK, 5_000))
    }

    @Test
    fun anyOtherResultIsARefusal() {
        assertEquals(ConsentClose.REFUSED, ConsentClose.classify(1, 0))
        assertEquals(
            ConsentClose.REFUSED,
            ConsentClose.classify(Activity.RESULT_FIRST_USER, 50),
        )
    }
}
