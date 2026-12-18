package com.glitch_vpn.core

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull

internal class NotificationTextsTest {
    private val required = mapOf(
        "title" to "Title",
        "channel" to "Channel",
        "connecting" to "Connecting",
        "connected" to "Connected",
        "disconnecting" to "Disconnecting",
        "disconnectAction" to "Disconnect",
        "bytes" to "B",
        "kilobytes" to "KB",
        "megabytes" to "MB",
        "gigabytes" to "GB",
        "terabytes" to "TB",
    )

    @Test
    fun theAppsReconnectingTextIsKept() {
        val texts = NotificationTexts.fromMap(required + ("reconnecting" to "Reconnecting"))
        assertEquals("Reconnecting", texts?.reconnecting)
    }

    @Test
    fun noReconnectingTextFallsBackToConnecting() {
        assertEquals("Connecting", NotificationTexts.fromMap(required)?.reconnecting)
    }

    @Test
    fun aBlankReconnectingTextFallsBackToConnecting() {
        assertEquals("Connecting", NotificationTexts.fromMap(required + ("reconnecting" to " "))?.reconnecting)
        assertEquals("Connecting", NotificationTexts.fromMap(required + ("reconnecting" to ""))?.reconnecting)
    }

    @Test
    fun switchingHasItsOwnOptionalText() {
        val texts = NotificationTexts.fromMap(required + ("switching" to "Switching"))
        assertEquals("Switching", texts?.switching)
        assertEquals("Connecting", texts?.connecting)
        assertEquals("Connected", texts?.connected)
        assertNull(NotificationTexts.fromMap(required)?.switching)
        assertNull(NotificationTexts.fromMap(required + ("switching" to " "))?.switching)
    }

    @Test
    fun aMissingRequiredTextIsNull() {
        assertNull(NotificationTexts.fromMap(required - "connecting"))
        assertNull(NotificationTexts.fromMap(required - "terabytes"))
        assertNull(NotificationTexts.fromMap(null))
    }
}
