package com.glitch_vpn.core

import kotlin.test.Test
import kotlin.test.assertEquals

internal class NotificationCaptionTest {
    private val words = NotificationTexts(
        "Client", "VPN status", "Starting", "Offline", "Switching",
        "Connected", "Stopping", "Disconnect", emptyList(),
    )

    @Test
    fun stateReplacesTheNameWithoutRepeatingIt() {
        for ((phase, title) in listOf(
            SessionPhase.Connecting to "Starting",
            SessionPhase.LinkLost to "Offline",
            SessionPhase.Connected to "Connected",
            SessionPhase.Disconnecting to "Stopping",
        )) {
            assertEquals(NotificationCaption(title, ""), words.caption(phase, false, "", "VPN") { "Client" })
        }
        assertEquals(NotificationCaption("Connected", "Spain"),
            words.caption(SessionPhase.Connected, false, "Spain", "VPN") { "Client" })
        assertEquals(NotificationCaption("Switching", ""),
            words.caption(SessionPhase.Connected, true, "Spain", "VPN") { "Client" })
    }

    @Test
    fun beforeTheFirstWordsOnlyTheNeutralNameStandsIn() {
        assertEquals(NotificationCaption("VPN", ""),
            null.caption(SessionPhase.Connecting, false, "", "VPN") { "Client" })
    }

    @Test
    fun aGivenTitleDoesNotReadTheAppLabel() {
        assertEquals(NotificationCaption("Client", "Connected"),
            words.caption(SessionPhase.Connected, false, "", null) { error("App label was read") })
    }

    @Test
    fun theUsualTitleAndAProxysAddressStay() {
        assertEquals(NotificationCaption("Client", "Connected"),
            words.caption(SessionPhase.Connected, false, "", null) { "Client" })
        assertEquals(NotificationCaption("Proxy 127.0.0.1:1080", ""),
            words.copy(title = "Proxy 127.0.0.1:1080", connected = "")
                .caption(SessionPhase.Connected, false, "", "VPN") { "Client" })
    }
}
