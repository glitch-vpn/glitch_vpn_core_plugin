package com.glitch_vpn.core

import android.content.ActivityNotFoundException
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue

internal class ConsentRequestTest {
    @Test
    fun aSecondRequestIsRefusedAndLeavesTheFirstPending() {
        val slot = ConsentRequest<String>()
        var stamps = 0
        var starts = 0
        assertTrue(slot.begin("first", { stamps += 1 }, { starts += 1 }))
        assertFalse(slot.begin("second", { stamps += 1 }, { starts += 1 }))
        assertEquals(1, stamps)
        assertEquals(1, starts)
        assertEquals("first", slot.pending)
        assertEquals("first", slot.take())
        assertNull(slot.pending)
        assertNull(slot.take())
    }

    @Test
    fun aThrowClearsThePendingRequest() {
        val slot = ConsentRequest<String>()
        assertFalse(slot.begin("first", {}, { throw ActivityNotFoundException() }))
        assertNull(slot.pending)
        assertFalse(slot.begin("second", {}, { throw SecurityException("blocked") }))
        assertNull(slot.pending)
        var starts = 0
        assertTrue(slot.begin("third", {}, { starts += 1 }))
        assertEquals(1, starts)
        assertEquals("third", slot.pending)
    }

    @Test
    fun replacingARequestClearsItWhenTheDialogThrows() {
        val slot = ConsentRequest<String>()
        assertTrue(slot.begin("first", {}, {}))
        var stamps = 0
        assertTrue(slot.beginReplacing("second", { stamps += 1 }, {}))
        assertEquals(1, stamps)
        assertEquals("second", slot.pending)
        assertFalse(
            slot.beginReplacing("third", {}, { throw ActivityNotFoundException() }),
        )
        assertNull(slot.pending)
    }
}
