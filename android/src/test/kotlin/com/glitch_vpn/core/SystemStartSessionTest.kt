package com.glitch_vpn.core

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNotEquals
import kotlin.test.assertNull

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
    fun aRestartNeverTakesTheReasonOfAnotherStart() {
        val others = listOf(
            SystemStarts.REASON_BOOT,
            SystemStarts.REASON_UPDATE,
            SystemStarts.REASON_QUICK_ACTION,
            SystemStarts.REASON_ALWAYS_ON,
        )
        for (other in others) {
            val session = SystemStartSession()
            session.onStart(other, sessionHeld = false)
            assertEquals(
                SystemStartArrival.Absorbed,
                session.onStart(SystemStarts.REASON_RESTART, sessionHeld = false),
                other,
            )
            assertEquals(other, session.readReason())
        }
    }

    @Test
    fun aQuickActionAndAlwaysOnTakeTheReasonOfARestart() {
        for (higher in listOf(SystemStarts.REASON_QUICK_ACTION, SystemStarts.REASON_ALWAYS_ON)) {
            val session = SystemStartSession()
            session.onStart(SystemStarts.REASON_RESTART, sessionHeld = false)
            session.readReason()
            assertEquals(SystemStartArrival.Raised, session.onStart(higher, sessionHeld = false), higher)
            assertEquals(SystemStartDecline.RunAgain, session.onDecline(sessionHeld = false), higher)
            assertEquals(higher, session.readReason())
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
    fun everyStartButAlwaysOnAcceptsEitherSessionKind() {
        val reasons = listOf(
            SystemStarts.REASON_BOOT,
            SystemStarts.REASON_UPDATE,
            SystemStarts.REASON_RESTART,
            SystemStarts.REASON_QUICK_ACTION,
        )
        for (reason in reasons) {
            for (kind in SessionKind.entries) {
                val held = ServiceSession<java.io.Closeable>()
                val session = SystemStartSession()
                assertEquals(SystemStartArrival.Begin, session.onStart(reason, held.held))
                assertEquals(reason, session.readReason())
                assertEquals(true, session.allowsConnect(kind, held = null, alwaysOn = null))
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
        assertEquals(true, session.allowsConnect(SessionKind.Tunnel, held = null, alwaysOn = null))
        assertEquals(false, session.allowsConnect(SessionKind.Proxy, held = null, alwaysOn = null))
        assertEquals(SystemStartDecline.Stop, session.onDecline(false))
        assertEquals(true, session.allowsConnect(SessionKind.Proxy, held = null, alwaysOn = null))
    }

    @Test
    fun aProxyTakesAnAlwaysOnTunnelsPlaceWhenAndroidSaysItIsOff() {
        val session = SystemStartSession()
        session.onStart(SystemStarts.REASON_ALWAYS_ON, false)
        session.readReason()
        session.connectBegan()
        val tunnel = SessionKind.Tunnel
        assertEquals(true, session.allowsConnect(SessionKind.Proxy, tunnel, alwaysOn = false))
        assertEquals(false, session.allowsConnect(SessionKind.Proxy, tunnel, alwaysOn = true))
        // Below Android 10 there is no answer.
        assertEquals(false, session.allowsConnect(SessionKind.Proxy, tunnel, alwaysOn = null))
        // The proxy let in has no tunnel for Android to answer about.
        assertEquals(true, session.allowsConnect(SessionKind.Proxy, SessionKind.Proxy, alwaysOn = null))
        assertEquals(true, session.allowsConnect(tunnel, tunnel, alwaysOn = true))
    }

    @Test
    fun alwaysOnSwitchedOnAfterAnAppsOwnStartKeepsTheTunnel() {
        val session = SystemStartSession()
        assertEquals(false, session.allowsConnect(SessionKind.Proxy, SessionKind.Tunnel, alwaysOn = true))
        assertEquals(true, session.allowsConnect(SessionKind.Proxy, SessionKind.Tunnel, alwaysOn = false))
    }

    @Test
    fun aRaisedAlwaysOnRequestCannotBeAnsweredWithAProxy() {
        val session = SystemStartSession()
        session.onStart(SystemStarts.REASON_BOOT, false)
        session.readReason()
        assertEquals(SystemStartArrival.Raised, session.onStart(SystemStarts.REASON_ALWAYS_ON, false))
        assertEquals(false, session.allowsConnect(SessionKind.Proxy, held = null, alwaysOn = null))
        assertEquals(SystemStartDecline.RunAgain, session.onDecline(false))
        assertEquals(SystemStarts.REASON_ALWAYS_ON, session.readReason())
        assertEquals(true, session.allowsConnect(SessionKind.Tunnel, held = null, alwaysOn = null))
    }

    @Test
    fun aCancelledStartIsNotCurrentAndItsHandlerReadsNothing() {
        val session = SystemStartSession()
        session.onStart(SystemStarts.REASON_BOOT, false)
        val attempt = checkNotNull(session.attempt)
        assertEquals(true, session.isCurrent(attempt))
        assertEquals(attempt, session.cancelPending(sessionHeld = false))
        assertEquals(false, session.isCurrent(attempt))
        assertNull(session.attempt)
        assertNull(session.readReason(attempt))
        assertNull(session.cancelPending(sessionHeld = false))
    }

    @Test
    fun aQuickActionIsDeclinedAndCancelledLikeAnyStart() {
        val session = SystemStartSession()
        assertEquals(SystemStartArrival.Begin, session.onStart(SystemStarts.REASON_QUICK_ACTION, false))
        assertEquals(SystemStarts.REASON_QUICK_ACTION, session.readReason())
        assertEquals(SystemStartDecline.Stop, session.onDecline(sessionHeld = false))

        session.onStart(SystemStarts.REASON_QUICK_ACTION, false)
        val attempt = checkNotNull(session.attempt)
        assertEquals(attempt, session.cancelPending(sessionHeld = false))
        assertEquals(false, session.isCurrent(attempt))
    }

    @Test
    fun alwaysOnStillTakesATunnelOnlyWhenItArrivesDuringAQuickAction() {
        val session = SystemStartSession()
        session.onStart(SystemStarts.REASON_QUICK_ACTION, false)
        assertEquals(SystemStartArrival.Raised, session.onStart(SystemStarts.REASON_ALWAYS_ON, false))
        assertEquals(false, session.allowsConnect(SessionKind.Proxy, held = null, alwaysOn = null))
        assertEquals(SystemStartArrival.Absorbed, session.onStart(SystemStarts.REASON_QUICK_ACTION, false))
        assertEquals(false, session.allowsConnect(SessionKind.Proxy, held = null, alwaysOn = null))
    }

    @Test
    fun aQuickActionDuringBootIsNotLostWhenTheHandlerDeclinesBoot() {
        val session = SystemStartSession()
        session.onStart(SystemStarts.REASON_BOOT, false)
        session.readReason()
        assertEquals(SystemStartArrival.Raised, session.onStart(SystemStarts.REASON_QUICK_ACTION, false))
        assertEquals(SystemStartDecline.RunAgain, session.onDecline(sessionHeld = false))
        assertEquals(SystemStarts.REASON_QUICK_ACTION, session.readReason())
    }

    @Test
    fun aDeclineOfAStartAlreadyCancelledLeavesNoIdleServiceUp() {
        val session = SystemStartSession()
        session.onStart(SystemStarts.REASON_BOOT, false)
        val cancelled = checkNotNull(session.attempt)
        session.cancelPending(sessionHeld = false)
        assertEquals(SystemStartDecline.StopIfIdle, session.onDecline(sessionHeld = false, cancelled))

        session.onStart(SystemStarts.REASON_BOOT, false)
        val next = checkNotNull(session.attempt)
        assertEquals(SystemStartDecline.StopIfIdle, session.onDecline(sessionHeld = false, cancelled))
        assertEquals(SystemStartDecline.StopIfIdle, session.onDecline(sessionHeld = false, null))
        assertEquals(true, session.isCurrent(next))
    }

    @Test
    fun aRevokeHoldsBackOnlyTheStartThatWasPreparing() {
        val session = SystemStartSession()
        session.onStart(SystemStarts.REASON_QUICK_ACTION, false)
        val revoked = checkNotNull(session.attempt)
        session.vpnRevoked()
        assertEquals(false, session.isCurrent(revoked))
        assertEquals(revoked, session.cancelPending(sessionHeld = false))

        session.onStart(SystemStarts.REASON_QUICK_ACTION, false)
        val next = checkNotNull(session.attempt)
        assertEquals(true, session.isCurrent(next))
        session.connectBegan()
        session.vpnRevoked()
        assertEquals(true, session.isCurrent(next))
    }

    @Test
    fun aRevokeDoesNotHoldBackAlwaysOn() {
        val session = SystemStartSession()
        session.onStart(SystemStarts.REASON_ALWAYS_ON, false)
        session.vpnRevoked()
        assertEquals(true, session.isCurrent(checkNotNull(session.attempt)))
    }

    @Test
    fun aHeldSessionIsStoppedByDisconnectNotCancelled() {
        val session = SystemStartSession()
        session.onStart(SystemStarts.REASON_BOOT, false)
        val attempt = checkNotNull(session.attempt)
        assertNull(session.cancelPending(sessionHeld = true))
        assertEquals(true, session.isCurrent(attempt))
    }

    @Test
    fun aStartAskedAfterTheCancelGetsItsOwnAttempt() {
        val session = SystemStartSession()
        session.onStart(SystemStarts.REASON_BOOT, false)
        val cancelled = checkNotNull(session.attempt)
        session.cancelPending(sessionHeld = false)
        assertEquals(SystemStartArrival.Begin, session.onStart(SystemStarts.REASON_ALWAYS_ON, false))
        val next = checkNotNull(session.attempt)
        assertNotEquals(cancelled, next)
        assertEquals(false, session.isCurrent(cancelled))
        assertNull(session.readReason(cancelled))
        assertEquals(SystemStarts.REASON_ALWAYS_ON, session.readReason(next))
    }

    @Test
    fun aStartThatFinishedIsNoLongerCurrent() {
        val session = SystemStartSession()
        session.onStart(SystemStarts.REASON_BOOT, false)
        val attempt = checkNotNull(session.attempt)
        session.finished()
        assertEquals(false, session.isCurrent(attempt))
    }

    @Test
    fun aRaisedReasonKeepsTheAttemptOfTheStartItRaised() {
        val session = SystemStartSession()
        session.onStart(SystemStarts.REASON_BOOT, false)
        val attempt = checkNotNull(session.attempt)
        session.onStart(SystemStarts.REASON_ALWAYS_ON, false)
        assertEquals(attempt, session.attempt)
    }
}
