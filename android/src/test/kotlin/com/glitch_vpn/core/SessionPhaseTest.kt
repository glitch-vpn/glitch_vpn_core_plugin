package com.glitch_vpn.core

import kotlin.test.Test
import kotlin.test.assertEquals

internal class SessionPhaseTest {
    private fun phase(
        foreground: Boolean = true,
        held: Boolean = true,
        connected: Boolean = true,
        stopAsked: Boolean = false,
        link: EngineLink? = null,
    ) = sessionPhase(foreground, held, connected, stopAsked, link)

    @Test
    fun aServiceThatIsNotUpIsIdle() {
        assertEquals(SessionPhase.Idle, phase(foreground = false, held = false, connected = false))
    }

    @Test
    fun aStartBeforeTheSessionIsHeldIsConnecting() {
        assertEquals(SessionPhase.Connecting, phase(held = false, connected = false))
    }

    @Test
    fun aHeldSessionWhoseEngineHasNotAnsweredIsConnecting() {
        assertEquals(SessionPhase.Connecting, phase(connected = false))
    }

    @Test
    fun anEngineThatAnswersIsConnectedWhetherOrNotTheCoreNamesTheLink() {
        assertEquals(SessionPhase.Connected, phase(link = null))
        assertEquals(SessionPhase.Connected, phase(link = EngineLink.Up))
    }

    @Test
    fun aLostLinkWhileConnectedIsLinkLost() {
        assertEquals(SessionPhase.LinkLost, phase(link = EngineLink.Down))
    }

    @Test
    fun aLostLinkBeforeTheConnectIsStillConnecting() {
        assertEquals(SessionPhase.Connecting, phase(connected = false, link = EngineLink.Down))
    }

    @Test
    fun aStopAskedIsDisconnectingInEveryState() {
        assertEquals(SessionPhase.Disconnecting, phase(stopAsked = true))
        assertEquals(SessionPhase.Disconnecting, phase(held = false, connected = false, stopAsked = true))
        assertEquals(SessionPhase.Disconnecting, phase(link = EngineLink.Down, stopAsked = true))
        assertEquals(SessionPhase.Disconnecting, phase(foreground = false, held = false, stopAsked = true))
    }
}
