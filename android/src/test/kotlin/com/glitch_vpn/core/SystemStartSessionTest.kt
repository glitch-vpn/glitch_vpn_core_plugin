package com.glitch_vpn.core

import kotlin.test.Test
import kotlin.test.assertEquals

internal class SystemStartSessionTest {
    @Test
    fun alwaysOnThenBootBeforeTheReadStaysAlwaysOn() {
        val session = SystemStartSession()
        assertEquals(
            SystemStartArrival.Begin,
            session.onStart(SystemStarts.REASON_ALWAYS_ON, sessionHeld = false),
        )
        assertEquals(
            SystemStartArrival.Absorbed,
            session.onStart(SystemStarts.REASON_BOOT, sessionHeld = false),
        )
        assertEquals(SystemStarts.REASON_ALWAYS_ON, session.readReason())
        assertEquals(SystemStartDecline.Stop, session.onDecline(sessionHeld = false))
    }

    @Test
    fun bootThenAlwaysOnBeforeTheReadIsWhatTheHandlerReads() {
        val session = SystemStartSession()
        assertEquals(
            SystemStartArrival.Begin,
            session.onStart(SystemStarts.REASON_BOOT, sessionHeld = false),
        )
        assertEquals(
            SystemStartArrival.Raised,
            session.onStart(SystemStarts.REASON_ALWAYS_ON, sessionHeld = false),
        )
        assertEquals(SystemStarts.REASON_ALWAYS_ON, session.readReason())
        assertEquals(SystemStartDecline.Stop, session.onDecline(sessionHeld = false))
    }

    @Test
    fun bootThenAlwaysOnAfterTheReadReRunsAndDoesNotStop() {
        val session = SystemStartSession()
        assertEquals(
            SystemStartArrival.Begin,
            session.onStart(SystemStarts.REASON_BOOT, sessionHeld = false),
        )
        assertEquals(SystemStarts.REASON_BOOT, session.readReason())
        assertEquals(
            SystemStartArrival.Raised,
            session.onStart(SystemStarts.REASON_ALWAYS_ON, sessionHeld = false),
        )
        assertEquals(SystemStartDecline.RunAgain, session.onDecline(sessionHeld = false))
        assertEquals(SystemStarts.REASON_ALWAYS_ON, session.readReason())
        assertEquals(SystemStartDecline.Stop, session.onDecline(sessionHeld = false))
    }

    @Test
    fun updateThenAlwaysOnAfterTheReadReRunsAndDoesNotStop() {
        val session = SystemStartSession()
        assertEquals(
            SystemStartArrival.Begin,
            session.onStart(SystemStarts.REASON_UPDATE, sessionHeld = false),
        )
        assertEquals(SystemStarts.REASON_UPDATE, session.readReason())
        assertEquals(
            SystemStartArrival.Raised,
            session.onStart(SystemStarts.REASON_ALWAYS_ON, sessionHeld = false),
        )
        assertEquals(SystemStartDecline.RunAgain, session.onDecline(sessionHeld = false))
        assertEquals(SystemStarts.REASON_ALWAYS_ON, session.readReason())
        assertEquals(SystemStartDecline.Stop, session.onDecline(sessionHeld = false))
    }

    @Test
    fun alwaysOnThenUpdateDoesNotLowerTheReason() {
        val session = SystemStartSession()
        assertEquals(
            SystemStartArrival.Begin,
            session.onStart(SystemStarts.REASON_ALWAYS_ON, sessionHeld = false),
        )
        assertEquals(
            SystemStartArrival.Absorbed,
            session.onStart(SystemStarts.REASON_UPDATE, sessionHeld = false),
        )
        assertEquals(SystemStarts.REASON_ALWAYS_ON, session.readReason())
    }

    @Test
    fun restartOutranksBootAndUpdate() {
        for (low in listOf(SystemStarts.REASON_BOOT, SystemStarts.REASON_UPDATE)) {
            val session = SystemStartSession()
            assertEquals(SystemStartArrival.Begin, session.onStart(low, sessionHeld = false), low)
            assertEquals(low, session.readReason(), low)
            assertEquals(
                SystemStartArrival.Raised,
                session.onStart(SystemStarts.REASON_RESTART, sessionHeld = false),
                low,
            )
            assertEquals(SystemStartDecline.RunAgain, session.onDecline(sessionHeld = false), low)
            assertEquals(SystemStarts.REASON_RESTART, session.readReason(), low)
        }
    }

    @Test
    fun anEqualRankKeepsTheEarlierReason() {
        val bootFirst = SystemStartSession()
        assertEquals(
            SystemStartArrival.Begin,
            bootFirst.onStart(SystemStarts.REASON_BOOT, sessionHeld = false),
        )
        assertEquals(
            SystemStartArrival.Absorbed,
            bootFirst.onStart(SystemStarts.REASON_UPDATE, sessionHeld = false),
        )
        assertEquals(SystemStarts.REASON_BOOT, bootFirst.readReason())

        val updateFirst = SystemStartSession()
        assertEquals(
            SystemStartArrival.Begin,
            updateFirst.onStart(SystemStarts.REASON_UPDATE, sessionHeld = false),
        )
        assertEquals(
            SystemStartArrival.Absorbed,
            updateFirst.onStart(SystemStarts.REASON_BOOT, sessionHeld = false),
        )
        assertEquals(SystemStarts.REASON_UPDATE, updateFirst.readReason())

        val alwaysFirst = SystemStartSession()
        assertEquals(
            SystemStartArrival.Begin,
            alwaysFirst.onStart(SystemStarts.REASON_ALWAYS_ON, sessionHeld = false),
        )
        assertEquals(
            SystemStartArrival.Absorbed,
            alwaysFirst.onStart(SystemStarts.REASON_RESTART, sessionHeld = false),
        )
        assertEquals(SystemStarts.REASON_ALWAYS_ON, alwaysFirst.readReason())

        val restartFirst = SystemStartSession()
        assertEquals(
            SystemStartArrival.Begin,
            restartFirst.onStart(SystemStarts.REASON_RESTART, sessionHeld = false),
        )
        assertEquals(
            SystemStartArrival.Absorbed,
            restartFirst.onStart(SystemStarts.REASON_ALWAYS_ON, sessionHeld = false),
        )
        assertEquals(SystemStarts.REASON_RESTART, restartFirst.readReason())
    }

    @Test
    fun aDeclineDoesNotStopAConnectOneOfThemBegan() {
        val raised = SystemStartSession()
        assertEquals(
            SystemStartArrival.Begin,
            raised.onStart(SystemStarts.REASON_BOOT, sessionHeld = false),
        )
        assertEquals(SystemStarts.REASON_BOOT, raised.readReason())
        raised.connectBegan()
        assertEquals(
            SystemStartArrival.Raised,
            raised.onStart(SystemStarts.REASON_ALWAYS_ON, sessionHeld = false),
        )
        assertEquals(SystemStartDecline.KeepConnect, raised.onDecline(sessionHeld = false))

        val absorbed = SystemStartSession()
        assertEquals(
            SystemStartArrival.Begin,
            absorbed.onStart(SystemStarts.REASON_ALWAYS_ON, sessionHeld = false),
        )
        absorbed.connectBegan()
        assertEquals(
            SystemStartArrival.Absorbed,
            absorbed.onStart(SystemStarts.REASON_BOOT, sessionHeld = false),
        )
        assertEquals(SystemStartDecline.KeepConnect, absorbed.onDecline(sessionHeld = false))

        val sameRank = SystemStartSession()
        assertEquals(
            SystemStartArrival.Begin,
            sameRank.onStart(SystemStarts.REASON_BOOT, sessionHeld = false),
        )
        sameRank.readReason()
        sameRank.connectBegan()
        assertEquals(
            SystemStartArrival.Absorbed,
            sameRank.onStart(SystemStarts.REASON_UPDATE, sessionHeld = false),
        )
        assertEquals(SystemStartDecline.KeepConnect, sameRank.onDecline(sessionHeld = false))
    }

    @Test
    fun aStartOverALiveTunnelDoesNotChangeTheReasonOrStop() {
        val session = SystemStartSession()
        assertEquals(
            SystemStartArrival.Begin,
            session.onStart(SystemStarts.REASON_BOOT, sessionHeld = false),
        )
        assertEquals(SystemStarts.REASON_BOOT, session.readReason())
        assertEquals(
            SystemStartArrival.KeepSession,
            session.onStart(SystemStarts.REASON_ALWAYS_ON, sessionHeld = true),
        )
        assertEquals(SystemStarts.REASON_BOOT, session.readReason())
        assertEquals(SystemStartDecline.KeepConnect, session.onDecline(sessionHeld = true))
    }

    @Test
    fun afterAStopTheNextStartBeginsAgain() {
        val session = SystemStartSession()
        assertEquals(
            SystemStartArrival.Begin,
            session.onStart(SystemStarts.REASON_BOOT, sessionHeld = false),
        )
        assertEquals(SystemStarts.REASON_BOOT, session.readReason())
        assertEquals(SystemStartDecline.Stop, session.onDecline(sessionHeld = false))
        assertEquals(
            SystemStartArrival.Begin,
            session.onStart(SystemStarts.REASON_UPDATE, sessionHeld = false),
        )
        assertEquals(SystemStarts.REASON_UPDATE, session.readReason())
    }

    @Test
    fun bootUpdateAndStickyRestartAcceptEitherSessionKind() {
        for (reason in listOf(SystemStarts.REASON_BOOT, SystemStarts.REASON_UPDATE, SystemStarts.REASON_RESTART)) {
            for (kind in SessionKind.entries) {
                val held = ServiceSession()
                val session = SystemStartSession()
                assertEquals(SystemStartArrival.Begin, session.onStart(reason, held.held))
                assertEquals(reason, session.readReason())
                assertEquals(true, session.allowsConnect(kind))
                session.connectBegan()
                held.hold(kind)
                assertEquals(SystemStartDecline.KeepConnect, session.onDecline(held.held))
                assertEquals(SystemStartArrival.KeepSession, session.onStart(reason, held.held))
                held.release()
                session.finished()
                assertEquals(SystemStartArrival.Begin, session.onStart(reason, held.held))
            }
        }
    }

    @Test
    fun alwaysOnAllowsTunnelAndLetsTheAppDeclineProxy() {
        val session = SystemStartSession()
        assertEquals(SystemStartArrival.Begin, session.onStart(SystemStarts.REASON_ALWAYS_ON, false))
        assertEquals(SystemStarts.REASON_ALWAYS_ON, session.readReason())
        assertEquals(true, session.allowsConnect(SessionKind.Tunnel))
        assertEquals(false, session.allowsConnect(SessionKind.Proxy))
        assertEquals(SystemStartDecline.Stop, session.onDecline(false))
        assertEquals(true, session.allowsConnect(SessionKind.Proxy))
    }

    @Test
    fun aRaisedAlwaysOnRequestCannotBeAnsweredWithAProxy() {
        val session = SystemStartSession()
        session.onStart(SystemStarts.REASON_BOOT, false)
        session.readReason()
        assertEquals(SystemStartArrival.Raised, session.onStart(SystemStarts.REASON_ALWAYS_ON, false))
        assertEquals(false, session.allowsConnect(SessionKind.Proxy))
        assertEquals(SystemStartDecline.RunAgain, session.onDecline(false))
        assertEquals(SystemStarts.REASON_ALWAYS_ON, session.readReason())
        assertEquals(true, session.allowsConnect(SessionKind.Tunnel))
    }
}
