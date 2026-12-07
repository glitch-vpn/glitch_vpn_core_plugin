package com.glitch_vpn.core

import kotlin.test.Test
import kotlin.test.assertEquals

internal class SystemStartSessionTest {
    @Test
    fun alwaysOnThenBootBeforeTheReadStaysAlwaysOn() {
        val session = SystemStartSession()
        assertEquals(
            SystemStartArrival.Begin,
            session.onStart(SystemStarts.REASON_ALWAYS_ON, tunnelUp = false),
        )
        assertEquals(
            SystemStartArrival.Absorbed,
            session.onStart(SystemStarts.REASON_BOOT, tunnelUp = false),
        )
        assertEquals(SystemStarts.REASON_ALWAYS_ON, session.readReason())
        assertEquals(SystemStartDecline.Stop, session.onDecline(tunnelUp = false))
    }

    @Test
    fun bootThenAlwaysOnBeforeTheReadIsWhatTheHandlerReads() {
        val session = SystemStartSession()
        assertEquals(
            SystemStartArrival.Begin,
            session.onStart(SystemStarts.REASON_BOOT, tunnelUp = false),
        )
        assertEquals(
            SystemStartArrival.Raised,
            session.onStart(SystemStarts.REASON_ALWAYS_ON, tunnelUp = false),
        )
        assertEquals(SystemStarts.REASON_ALWAYS_ON, session.readReason())
        assertEquals(SystemStartDecline.Stop, session.onDecline(tunnelUp = false))
    }

    @Test
    fun bootThenAlwaysOnAfterTheReadReRunsAndDoesNotStop() {
        val session = SystemStartSession()
        assertEquals(
            SystemStartArrival.Begin,
            session.onStart(SystemStarts.REASON_BOOT, tunnelUp = false),
        )
        assertEquals(SystemStarts.REASON_BOOT, session.readReason())
        assertEquals(
            SystemStartArrival.Raised,
            session.onStart(SystemStarts.REASON_ALWAYS_ON, tunnelUp = false),
        )
        assertEquals(SystemStartDecline.RunAgain, session.onDecline(tunnelUp = false))
        assertEquals(SystemStarts.REASON_ALWAYS_ON, session.readReason())
        assertEquals(SystemStartDecline.Stop, session.onDecline(tunnelUp = false))
    }

    @Test
    fun updateThenAlwaysOnAfterTheReadReRunsAndDoesNotStop() {
        val session = SystemStartSession()
        assertEquals(
            SystemStartArrival.Begin,
            session.onStart(SystemStarts.REASON_UPDATE, tunnelUp = false),
        )
        assertEquals(SystemStarts.REASON_UPDATE, session.readReason())
        assertEquals(
            SystemStartArrival.Raised,
            session.onStart(SystemStarts.REASON_ALWAYS_ON, tunnelUp = false),
        )
        assertEquals(SystemStartDecline.RunAgain, session.onDecline(tunnelUp = false))
        assertEquals(SystemStarts.REASON_ALWAYS_ON, session.readReason())
        assertEquals(SystemStartDecline.Stop, session.onDecline(tunnelUp = false))
    }

    @Test
    fun alwaysOnThenUpdateDoesNotLowerTheReason() {
        val session = SystemStartSession()
        assertEquals(
            SystemStartArrival.Begin,
            session.onStart(SystemStarts.REASON_ALWAYS_ON, tunnelUp = false),
        )
        assertEquals(
            SystemStartArrival.Absorbed,
            session.onStart(SystemStarts.REASON_UPDATE, tunnelUp = false),
        )
        assertEquals(SystemStarts.REASON_ALWAYS_ON, session.readReason())
    }

    @Test
    fun restartOutranksBootAndUpdate() {
        for (low in listOf(SystemStarts.REASON_BOOT, SystemStarts.REASON_UPDATE)) {
            val session = SystemStartSession()
            assertEquals(SystemStartArrival.Begin, session.onStart(low, tunnelUp = false), low)
            assertEquals(low, session.readReason(), low)
            assertEquals(
                SystemStartArrival.Raised,
                session.onStart(SystemStarts.REASON_RESTART, tunnelUp = false),
                low,
            )
            assertEquals(SystemStartDecline.RunAgain, session.onDecline(tunnelUp = false), low)
            assertEquals(SystemStarts.REASON_RESTART, session.readReason(), low)
        }
    }

    @Test
    fun anEqualRankKeepsTheEarlierReason() {
        val bootFirst = SystemStartSession()
        assertEquals(
            SystemStartArrival.Begin,
            bootFirst.onStart(SystemStarts.REASON_BOOT, tunnelUp = false),
        )
        assertEquals(
            SystemStartArrival.Absorbed,
            bootFirst.onStart(SystemStarts.REASON_UPDATE, tunnelUp = false),
        )
        assertEquals(SystemStarts.REASON_BOOT, bootFirst.readReason())

        val updateFirst = SystemStartSession()
        assertEquals(
            SystemStartArrival.Begin,
            updateFirst.onStart(SystemStarts.REASON_UPDATE, tunnelUp = false),
        )
        assertEquals(
            SystemStartArrival.Absorbed,
            updateFirst.onStart(SystemStarts.REASON_BOOT, tunnelUp = false),
        )
        assertEquals(SystemStarts.REASON_UPDATE, updateFirst.readReason())

        val alwaysFirst = SystemStartSession()
        assertEquals(
            SystemStartArrival.Begin,
            alwaysFirst.onStart(SystemStarts.REASON_ALWAYS_ON, tunnelUp = false),
        )
        assertEquals(
            SystemStartArrival.Absorbed,
            alwaysFirst.onStart(SystemStarts.REASON_RESTART, tunnelUp = false),
        )
        assertEquals(SystemStarts.REASON_ALWAYS_ON, alwaysFirst.readReason())

        val restartFirst = SystemStartSession()
        assertEquals(
            SystemStartArrival.Begin,
            restartFirst.onStart(SystemStarts.REASON_RESTART, tunnelUp = false),
        )
        assertEquals(
            SystemStartArrival.Absorbed,
            restartFirst.onStart(SystemStarts.REASON_ALWAYS_ON, tunnelUp = false),
        )
        assertEquals(SystemStarts.REASON_RESTART, restartFirst.readReason())
    }

    @Test
    fun aDeclineDoesNotStopAConnectOneOfThemBegan() {
        val raised = SystemStartSession()
        assertEquals(
            SystemStartArrival.Begin,
            raised.onStart(SystemStarts.REASON_BOOT, tunnelUp = false),
        )
        assertEquals(SystemStarts.REASON_BOOT, raised.readReason())
        raised.connectBegan()
        assertEquals(
            SystemStartArrival.Raised,
            raised.onStart(SystemStarts.REASON_ALWAYS_ON, tunnelUp = false),
        )
        assertEquals(SystemStartDecline.KeepConnect, raised.onDecline(tunnelUp = false))

        val absorbed = SystemStartSession()
        assertEquals(
            SystemStartArrival.Begin,
            absorbed.onStart(SystemStarts.REASON_ALWAYS_ON, tunnelUp = false),
        )
        absorbed.connectBegan()
        assertEquals(
            SystemStartArrival.Absorbed,
            absorbed.onStart(SystemStarts.REASON_BOOT, tunnelUp = false),
        )
        assertEquals(SystemStartDecline.KeepConnect, absorbed.onDecline(tunnelUp = false))

        val sameRank = SystemStartSession()
        assertEquals(
            SystemStartArrival.Begin,
            sameRank.onStart(SystemStarts.REASON_BOOT, tunnelUp = false),
        )
        sameRank.readReason()
        sameRank.connectBegan()
        assertEquals(
            SystemStartArrival.Absorbed,
            sameRank.onStart(SystemStarts.REASON_UPDATE, tunnelUp = false),
        )
        assertEquals(SystemStartDecline.KeepConnect, sameRank.onDecline(tunnelUp = false))
    }

    @Test
    fun aStartOverALiveTunnelDoesNotChangeTheReasonOrStop() {
        val session = SystemStartSession()
        assertEquals(
            SystemStartArrival.Begin,
            session.onStart(SystemStarts.REASON_BOOT, tunnelUp = false),
        )
        assertEquals(SystemStarts.REASON_BOOT, session.readReason())
        assertEquals(
            SystemStartArrival.KeepTunnel,
            session.onStart(SystemStarts.REASON_ALWAYS_ON, tunnelUp = true),
        )
        assertEquals(SystemStarts.REASON_BOOT, session.readReason())
        assertEquals(SystemStartDecline.KeepConnect, session.onDecline(tunnelUp = true))
    }

    @Test
    fun afterAStopTheNextStartBeginsAgain() {
        val session = SystemStartSession()
        assertEquals(
            SystemStartArrival.Begin,
            session.onStart(SystemStarts.REASON_BOOT, tunnelUp = false),
        )
        assertEquals(SystemStarts.REASON_BOOT, session.readReason())
        assertEquals(SystemStartDecline.Stop, session.onDecline(tunnelUp = false))
        assertEquals(
            SystemStartArrival.Begin,
            session.onStart(SystemStarts.REASON_UPDATE, tunnelUp = false),
        )
        assertEquals(SystemStarts.REASON_UPDATE, session.readReason())
    }
}
